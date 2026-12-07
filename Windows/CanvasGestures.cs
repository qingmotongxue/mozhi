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
    enum ClickTarget { Blank, Fold }
    ClickTarget? previousClick;
    string? pressedFold, hoverFold;
    bool blankPressed, createOnRelease, pointerTraveled;
    sealed class TopicDrag(Box box, PointF grab)
    {
        public readonly Box Box = box;
        public readonly PointF Grab = grab, Origin = box.Bounds.Location;
        public readonly HashSet<Box> Members = [];
        public readonly List<(TopicDropTarget Target, int Depth)> Targets = [];
        public RectangleF InitialBounds, Slot;
        public int SubtreeDepth;
        public bool OverOriginal;
        public TopicDrop? Destination;
    }
    TopicDrag? topicDrag;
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
        return BoxAt(World(client))?.Topic.Id;
    }

    Box? BoxAt(PointF point)
    {
        Box? top = null;
        foreach (var box in boxes.Values)
            if (box.Bounds.Contains(point)) top = box;
        return top;
    }

    Box? FoldAt(PointF point, Box? underPointer)
    {
        Box? top = null;
        foreach (var box in boxes.Values)
        {
            if (box.Hidden == 0 && (box.Children.Count == 0 || (underPointer is { Floating: false } && box.Id != hoverFold))) continue;
            if (RectangleF.Inflate(Badge(box), 4 / ScaleFactor, 4 / ScaleFactor).Contains(point)) top = box;
        }
        return top;
    }

    static RectangleF SubtreeBounds(Box box)
    {
        var area = box.Hidden > 0 ? RectangleF.Union(box.Bounds, Badge(box)) : box.Bounds;
        foreach (var child in box.Children) area = RectangleF.Union(area, SubtreeBounds(child));
        return area;
    }

    void MoveDraggedTopic(Point point)
    {
        if (topicDrag is not { } drag || !pointerTraveled || sheet is null) return;
        if (drag.Members.Count == 0)
        {
            void Record(Box b) { drag.Members.Add(b); foreach (var child in b.Children) Record(child); }
            Record(drag.Box);
            drag.InitialBounds = SubtreeBounds(drag.Box);
            drag.SubtreeDepth = sheet.Walk(drag.Box.Topic).Max(row => row.Depth);
            bool balanced = root?.Topic.BalancedLayout == true;
            foreach (var b in boxes.Values)
                if (!drag.Members.Contains(b))
                    drag.Targets.Add((new(b.Id, b.Bounds, b.Side > 0, b.Parent != null && b.Group == "attached", b == root && balanced), b.Level));
            if (drag.Box.Parent is { } parent) InvalidateArea(RectangleF.Union(parent.Bounds, drag.Box.Bounds));
        }
        var cursor = World(point);
        float x = Math.Clamp(cursor.X - drag.Grab.X, -99_999, 99_999);
        float y = Math.Clamp(cursor.Y - drag.Grab.Y, -99_999, 99_999);
        float dx = x - drag.Box.Bounds.X, dy = y - drag.Box.Bounds.Y;
        var originalPoint = new PointF(cursor.X + drag.Box.Bounds.X - drag.Origin.X,
                                       cursor.Y + drag.Box.Bounds.Y - drag.Origin.Y);
        drag.OverOriginal = !drag.Box.Floating && drag.Members.Any(b => b.Bounds.Contains(originalPoint));
        UpdateDropTarget(drag, cursor, new RectangleF(x, y, drag.Box.Width, drag.Box.Height), ClientRectangle.Contains(point));
        if (dx == 0 && dy == 0) return;
        var before = drag.InitialBounds;
        before.Offset(drag.Box.Bounds.X - drag.Origin.X, drag.Box.Bounds.Y - drag.Origin.Y);
        foreach (var box in drag.Members) box.Bounds.Offset(dx, dy);
        if (arcs.Count != 0 || frames.Count != 0)
        {
            using var g = CreateGraphics();
            BuildAnnotations(g);
            Invalidate();
        }
        else
        {
            var after = before;
            after.Offset(dx, dy);
            InvalidateArea(before);
            InvalidateArea(after);
        }
    }

    float DropUnit => Math.Min(1.6f, 1 / Zoom);

    void UpdateDropTarget(TopicDrag drag, PointF point, RectangleF moving, bool insideCanvas)
    {
        TopicDrop? next = null;
        float best = float.PositiveInfinity, unit = DropUnit;
        if (insideCanvas)
            foreach (var (target, depth) in drag.Targets)
            {
                var result = target.Candidate(point, unit, drag.Destination) ?? target.EdgeContact(moving, point, unit, drag.Destination);
                if (result is not { } hit || hit.Distance >= best) continue;
                if (depth + drag.SubtreeDepth + (hit.Drop.Placement == DropPlacement.Child ? 1 : 0) >= 192) continue;
                if (drag.OverOriginal && hit.Distance > -16 * unit) continue;
                (next, best) = (hit.Drop, hit.Distance);
            }
        if (drag.Destination == next) return;
        if (drag.Destination is { } previous) InvalidateArea(RectangleF.Union(boxes[previous.Target].Bounds, drag.Slot));
        drag.Destination = next;
        if (next is not { } drop) return;
        var box = boxes[drop.Target];
        float cx = MidX(box), cy = MidY(box);
        if (drop.Placement == DropPlacement.Child)
            cx = drop.Right ? box.Bounds.Right + 66.5f * unit : box.Bounds.Left - 66.5f * unit;
        else
        {
            bool before = drop.Placement == DropPlacement.Before;
            float edge = before ? box.Bounds.Top : box.Bounds.Bottom;
            var gaps = box.Parent!.Children.Where(b => b.Side == box.Side && !drag.Members.Contains(b))
                .Select(b => before ? edge - b.Bounds.Bottom : b.Bounds.Top - edge).Where(gap => gap > 0);
            float offset = Math.Min(29 * unit, gaps.DefaultIfEmpty(30 * unit).Min() / 2);
            cy = edge + (before ? -offset : offset);
        }
        drag.Slot = new(cx - 14.5f * unit, cy - 4.5f * unit, 29 * unit, 9 * unit);
        InvalidateArea(RectangleF.Union(box.Bounds, drag.Slot));
    }

    void DrawDropConnection(Graphics graphics)
    {
        if (topicDrag is not { Destination: { } drop } drag || !boxes.TryGetValue(drop.Target, out var target)) return;
        float unit = DropUnit;
        if (drop.Placement == DropPlacement.Child)
        {
            using var pen = new Pen(Green, 1.6f * unit);
            using var outline = Rounded(RectangleF.Inflate(target.Bounds, 3 * unit, 3 * unit), 9);
            graphics.DrawPath(pen, outline);
            graphics.DrawLine(pen, drop.Right ? target.Bounds.Right : target.Bounds.Left, MidY(target),
                              drop.Right ? drag.Slot.Left : drag.Slot.Right, MidY(target));
        }
    }

    void DrawInsertionSlot(Graphics graphics)
    {
        if (topicDrag is not { Destination: { } drop } drag) return;
        float unit = DropUnit;
        using var slot = Rounded(drag.Slot, 3 * unit);
        using var rim = new Pen(Paper, 4 * unit);
        graphics.DrawPath(rim, slot);
        if (drop.Placement == DropPlacement.Child)
        {
            using var outline = new Pen(Green, 2 * unit);
            graphics.DrawPath(outline, slot);
        }
        else
        {
            using var fill = new SolidBrush(Green);
            graphics.FillPath(fill, slot);
        }
    }

    void InvalidateArea(RectangleF world)
    {
        var origin = ScreenPoint(world.Location);
        var area = new RectangleF(origin, new SizeF(world.Width * ScaleFactor, world.Height * ScaleFactor));
        Invalidate(Rectangle.Ceiling(RectangleF.Inflate(area, 8, 8)));
    }

    void ShowFold(string? id)
    {
        if (id == hoverFold) return;
        if (hoverFold is not null && boxes.TryGetValue(hoverFold, out var old)) InvalidateArea(Badge(old));
        hoverFold = id;
        if (id is not null && boxes.TryGetValue(id, out var next)) InvalidateArea(Badge(next));
    }

    (Box Box, RectangleF Area, int X, int Y)? ImageHandle(PointF point)
    {
        if (imageId is null || !boxes.TryGetValue(imageId, out var box) || ImageArea(box) is not { } area) return null;
        for (int x = -1; x <= 1; x += 2)
            for (int y = -1; y <= 1; y += 2)
                if (Near(point, Corner(area, x, y))) return (box, area, x, y);
        return null;
    }

    (Arc Arc, int Handle)? ActiveCurveHandle(PointF point)
    {
        if (objectId is null || arcs.FirstOrDefault(a => a.Item.Id == objectId) is not { } arc) return null;
        if (Near(point, arc.Curve.First)) return (arc, 1);
        if (Near(point, arc.Curve.Second)) return (arc, 2);
        return null;
    }

    bool PressObject(MouseEventArgs e,PointF p)
    {
        if (relationFrom is not null || (ModifierKeys & (Keys.Control|Keys.Shift))!=0) return false;
        if (ImageHandle(p) is { } image)
        {
            imageDrag = new(image.Box.Id, image.Area.Size, image.Box.TextSize, e.Location,
                ScreenPoint(Corner(image.Area, -image.X, -image.Y)), image.X, image.Y, ScaleFactor, pan);
            Cursor = image.X == image.Y ? Cursors.SizeNWSE : Cursors.SizeNESW;
            Capture = true;
            return true;
        }
        if (ActiveCurveHandle(p) is { } handle)
        {
            BeginCurveDrag(handle.Arc, handle.Handle, e.Location);
            return true;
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
    bool PressBackground(MouseEventArgs e,PointF p)
    {
        if (relationFrom is not null) { CancelGesture(); return false; }
        var hit=frames.FirstOrDefault(f=>RectangleF.Inflate(f.Area,HitRadius,HitRadius).Contains(p) || f.Label.Contains(p));
        if (hit is null) { ClearObjectSelection(); return true; }
        SelectAnnotation(hit.Item.Id);
        if (e.Clicks>1) RenameObject();
        return false;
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
        topicDrag=null; pressedFold=null; blankPressed=false; pointerTraveled=false;
        if (!panDown) Capture=false;
        Cursor=Cursors.Default; Invalidate();
    }
    protected override void OnMouseCaptureChanged(EventArgs e)
    {
        base.OnMouseCaptureChanged(e);
        if (!Capture && (curveDrag is not null || imageDrag is not null || topicDrag is not null || pressedFold is not null || blankPressed))
            CancelGesture();
    }
    void ShowCanvasMenu(MouseEventArgs e)
    {
        var p=World(e.Location);
        var b=BoxAt(p);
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
