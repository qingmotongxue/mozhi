using System.Drawing.Drawing2D;
using Mozhi.Core;

namespace Mozhi.Windows;

internal sealed partial class MapCanvas
{
    sealed record ImageDrag(string Id, SizeF Initial, SizeF TextSize, Point Start, PointF FixedCorner, int X, int Y, float Scale, PointF Pan)
    {
        public SizeF Size=Initial;
        public bool Moved;
    }
    ImageDrag? imageDrag;
    public event Action<Point>? MenuRequested;
    static RectangleF? ImageArea(Box b) => b.Image is { } image ? new(MidX(b)-image.Width/2,b.Bounds.Top+7,image.Width,image.Height) : null;
    static PointF Corner(RectangleF r,int x,int y) => new(x<0?r.Left:r.Right,y<0?r.Top:r.Bottom);
    float HitRadius => 7*DeviceDpi/96f/ScaleFactor;
    bool Near(PointF a,PointF b) => Math.Abs(a.X-b.X)<=HitRadius && Math.Abs(a.Y-b.Y)<=HitRadius;
    void DrawHandle(Graphics g,PointF p)
    {
        float radius=HitRadius*.57f;
        var rect=new RectangleF(p.X-radius,p.Y-radius,2*radius,2*radius);
        using var pen=new Pen(Green,1.3f*DeviceDpi/96f/ScaleFactor);
        g.FillEllipse(Brushes.White,rect); g.DrawEllipse(pen,rect);
    }
    void DrawImageHandles(Graphics g,RectangleF area)
    {
        using var pen=new Pen(Green,1.2f*DeviceDpi/96f/ScaleFactor);
        g.DrawRectangle(pen,area);
        foreach (int x in new[]{-1,1}) foreach (int y in new[]{-1,1}) DrawHandle(g,Corner(area,x,y));
    }
    public void SelectImage(string id) { imageId=id; objectId=null; extraTopics.Clear(); Focus(); Invalidate(); }
    public string? TopicAt(Point client)
    {
        using var g=CreateGraphics(); LayoutIfNeeded(g);
        return boxes.Values.FirstOrDefault(b=>b.Bounds.Contains(World(client)))?.Topic.Id;
    }

    bool PressObject(MouseEventArgs e,PointF p)
    {
        if (relationFrom is not null || (ModifierKeys & (Keys.Control|Keys.Shift))!=0) return false;
        if (imageId is not null && boxes.TryGetValue(imageId,out var b) && ImageArea(b) is { } area)
            foreach (int x in new[]{-1,1}) foreach (int y in new[]{-1,1})
                if (Near(p,Corner(area,x,y)))
                {
                    imageDrag=new(imageId,area.Size,b.TextSize,e.Location,ScreenPoint(Corner(area,-x,-y)),x,y,ScaleFactor,pan);
                    Cursor=x==y?Cursors.SizeNWSE:Cursors.SizeNESW; Capture=true; return true;
                }
        var active=arcs.FirstOrDefault(a=>a.Item.Id==objectId);
        if (active is not null)
        {
            int handle=Near(p,active.Curve.First)?1:Near(p,active.Curve.Second)?2:0;
            if (handle!=0) { BeginCurveDrag(active,handle,e.Location); return true; }
        }
        foreach (var arc in arcs.AsEnumerable().Reverse())
        {
            using var path=PathFor(arc.Curve);
            using var hit=new Pen(Color.Black,2*HitRadius);
            if (!(arc.Item.Title.Length>0 && arc.Label.Contains(p)) && !path.IsOutlineVisible(p,hit)) continue;
            SelectAnnotation(arc.Item.Id);
            if (e.Clicks>1) RenameObject(); else BeginCurveDrag(arc,0,e.Location);
            return true;
        }
        return false;
    }
    void BeginCurveDrag(Arc a,int handle,Point start)
    { curveDrag=new(a.Item.Id,handle,start,a.Curve.Handles); Capture=true; Cursor=Cursors.SizeAll; }
    void PressBackground(MouseEventArgs e,PointF p)
    {
        if (relationFrom is not null) { CancelGesture(); return; }
        var hit=frames.FirstOrDefault(f=>RectangleF.Inflate(f.Area,HitRadius,HitRadius).Contains(p) || f.Label.Contains(p));
        if (hit is null) { ClearObjectSelection(); return; }
        SelectAnnotation(hit.Item.Id);
        if (e.Clicks>1) RenameObject();
    }
    bool MoveObject(Point point)
    {
        if (imageDrag is { } image)
        {
            var delta=new PointF(point.X-image.Start.X,point.Y-image.Start.Y);
            if (!image.Moved && Math.Abs(delta.X)+Math.Abs(delta.Y)<3) return true;
            image.Moved=true;
            float inset=12*DeviceDpi/96f;
            SizeF avail=new(Math.Max(1,Width-2*inset),Math.Max(1,Height-2*inset));
            var next=ImageSizing.Drag(image.Initial,image.TextSize,avail,image.Scale,delta,image.X,image.Y);
            image.Size=next.Size; zoom=next.Scale*96f/DeviceDpi;
            invalidScene=true;
            using var g=CreateGraphics(); LayoutIfNeeded(g);
            var box=boxes[image.Id]; var area=ImageArea(box)!.Value; var fixedWorld=Corner(area,-image.X,-image.Y);
            pan=new(image.FixedCorner.X-Width/2f-fixedWorld.X*ScaleFactor,image.FixedCorner.Y-Height/2f-fixedWorld.Y*ScaleFactor);
            var tl=ScreenPoint(box.Bounds.Location);
            var br=ScreenPoint(new(box.Bounds.Right,box.Bounds.Bottom));
            pan.X+=Math.Max(0,inset-tl.X)-Math.Max(0,br.X-Width+inset);
            pan.Y+=Math.Max(0,inset-tl.Y)-Math.Max(0,br.Y-Height+inset);
            ZoomChanged?.Invoke(); Invalidate(); return true;
        }
        if (curveDrag is { } curve)
        {
            float dx=(point.X-curve.Start.X)/ScaleFactor,dy=(point.Y-curve.Start.Y)/ScaleFactor;
            PointF Move(PointF p)=>new(Math.Clamp(p.X+dx,-99999,99999),Math.Clamp(p.Y+dy,-99999,99999));
            curve.Current=new(curve.Handle==2?curve.Initial.First:Move(curve.Initial.First),curve.Handle==1?curve.Initial.Second:Move(curve.Initial.Second));
            invalidScene=true; Invalidate(); return true;
        }
        if (relationFrom is not null && !panDown) { hoverWorld=World(point); Invalidate(); return true; }
        if (!panDown && imageId is not null && boxes.TryGetValue(imageId,out var item) && ImageArea(item) is { } rect)
        {
            var p=World(point);
            Cursor=Near(p,Corner(rect,-1,-1)) || Near(p,Corner(rect,1,1)) ? Cursors.SizeNWSE :
                Near(p,Corner(rect,-1,1)) || Near(p,Corner(rect,1,-1)) ? Cursors.SizeNESW:Cursors.Default;
        }
        return false;
    }
    bool ReleaseObject()
    {
        if (imageDrag is { } image)
        {
            imageDrag=null; Capture=false; Cursor=Cursors.Default;
            if (image.Moved && image.Size!=image.Initial && sheet is not null) Edit?.Invoke(()=>sheet.Find(image.Id).Topic.ResizeImage(image.Size));
        }
        else if (curveDrag is { } curve)
        {
            curveDrag=null; Capture=false; Cursor=Cursors.Default;
            if (curve.Initial!=curve.Current && sheet?.Relationships.FirstOrDefault(r=>r.Id==curve.Id) is { } rel)
                Edit?.Invoke(()=>rel.SetHandles(curve.Current));
        }
        else return false;
        invalidScene=true; Invalidate(); return true;
    }
    public void CancelGesture()
    {
        if (imageDrag is { } image) { pan=image.Pan; zoom=image.Scale*96f/DeviceDpi; ZoomChanged?.Invoke(); }
        curveDrag=null; imageDrag=null; relationFrom=null; invalidScene=true;
        if (!panDown) Capture=false;
        Cursor=Cursors.Default; Invalidate();
    }
    protected override void OnMouseCaptureChanged(EventArgs e)
    {
        base.OnMouseCaptureChanged(e);
        if (!Capture && (curveDrag is not null || imageDrag is not null)) CancelGesture();
    }
    void ShowCanvasMenu(MouseEventArgs e)
    {
        var p=World(e.Location);
        var b=boxes.Values.FirstOrDefault(b=>b.Bounds.Contains(p));
        if (b is not null)
        {
            if (objectId is not null || !SelectedTopics().Contains(b.Topic.Id)) PickTopic(b,e);
            if (ImageArea(b)?.Contains(p)==true) SelectImage(b.Topic.Id);
        }
        else
        {
            using var pen=new Pen(Color.Black,2*HitRadius);
            var arc=arcs.FirstOrDefault(a=>{ using var path=PathFor(a.Curve); return (a.Item.Title.Length>0 && a.Label.Contains(p)) || path.IsOutlineVisible(p,pen); });
            if (arc is not null) SelectAnnotation(arc.Item.Id);
            else if (frames.FirstOrDefault(f=>f.Area.Contains(p)||f.Label.Contains(p)) is { } frame) SelectAnnotation(frame.Item.Id);
        }
        MenuRequested?.Invoke(e.Location);
    }
}
