using System.Drawing.Drawing2D;
using Mozhi.Core;

namespace Mozhi.Windows;

internal sealed partial class MapCanvas
{
    sealed record Frame(Boundary Item, RectangleF Area, RectangleF Label, Color Tone);
    sealed record Arc(Relationship Item, RelationCurve Curve, RectangleF Label);
    readonly List<Frame> frames=[];
    readonly List<Arc> arcs=[];
    readonly HashSet<string> extraTopics=[];
    string? objectId, imageId, relationFrom;
    InlineTitle? objectEditor;
    PointF hoverWorld;
    sealed record CurveDrag(string Id, int Handle, Point Start, CurveHandles Initial) { public CurveHandles Current=Initial; }
    CurveDrag? curveDrag;
    public event Func<Action,bool>? Edit;
    public event Action<string>? Feedback;
    static readonly Color Purple=Color.FromArgb(130,88,121);

    static void ReserveBoundarySpace(Box owner)
    {
        if (owner.Children.Count==0) return;
        var records=owner.Topic.Boundaries.ToList();
        if (records.Count==0) return;
        var children=owner.Topic.Children();
        var byId=owner.Children.ToDictionary(b=>b.Topic.Id);
        foreach (var record in records)
        {
            if (record.Range is not { } range || range.Last>=children.Count) continue;
            var first=byId[children[range.First].Id]; var last=byId[children[range.Last].Id];
            first.Before=Math.Max(first.Before,record.Title.Length==0?13:34);
            last.After=Math.Max(last.After,13);
        }
    }
    RectangleF LabelRect(Graphics g,string title,PointF position,bool frame)
    {
        float width=Math.Clamp(g.MeasureString(title.Length==0?"命名":title,smallFont,360).Width+12,22,372);
        return new(frame?position.X:position.X-width/2,position.Y-10,width,20);
    }
    void BuildAnnotations(Graphics g)
    {
        frames.Clear(); arcs.Clear();
        RectangleF Collect(Box owner)
        {
            var area=owner.Bounds;
            if (owner.Children.Count==0) return area;
            var branchAreas=new Dictionary<string,RectangleF>();
            foreach (var child in owner.Children)
            {
                var branch=Collect(child);
                branchAreas[child.Topic.Id]=branch;
                area=RectangleF.Union(area,branch);
            }
            var records=owner.Topic.Boundaries.ToList();
            if (records.Count==0) return area;
            var children=owner.Topic.Children();
            foreach (var item in records)
            {
                if (item.Range is not { } range || range.Last>=children.Count) continue;
                var group=branchAreas[children[range.First].Id];
                for (int i=range.First+1;i<=range.Last;i++) group=RectangleF.Union(group,branchAreas[children[i].Id]);
                group.Inflate(11,11);
                var label=LabelRect(g,item.Title,new(group.Left+7,group.Top-6),true);
                frames.Add(new(item,group,label,Branch[owner.Children.First(b=>b.Topic.Id==children[range.First].Id).Color]));
                area=RectangleF.Union(area,group);
                if (item.Title.Length!=0) area=RectangleF.Union(area,label);
            }
            return area;
        }
        if (root is not null) Collect(root);
        foreach (var floating in floatingRoots) Collect(floating);
        if (imageId is not null && (!boxes.TryGetValue(imageId,out var owner) || owner.Image is null)) imageId=null;
        if (sheet is null) return;
        foreach (var rel in sheet.Relationships)
        {
            if (!boxes.TryGetValue(rel.From,out var from) || !boxes.TryGetValue(rel.To,out var to)) continue;
            var drag=curveDrag?.Id==rel.Id?curveDrag:null;
            var curve=RelationCurve.Between(from.Bounds,to.Bounds,from.Side,drag?.Current.First??rel.GetHandle(0),drag?.Current.Second??rel.GetHandle(1));
            arcs.Add(new(rel,curve,LabelRect(g,rel.Title,curve.Middle,false)));
        }
        if (objectId is not null && !frames.Any(f=>f.Item.Id==objectId) && !arcs.Any(a=>a.Item.Id==objectId)) objectId=null;
    }

    static GraphicsPath PathFor(RelationCurve c)
    {
        var path=new GraphicsPath(); path.AddBezier(c.Start,c.First,c.Second,c.End); return path;
    }
    IEnumerable<RectangleF> AnnotationBounds()
    {
        foreach (var f in frames) { yield return f.Area; if (f.Item.Title.Length!=0) yield return f.Label; }
        foreach (var a in arcs) { using var p=PathFor(a.Curve); yield return p.GetBounds(); if (a.Item.Title.Length!=0) yield return a.Label; }
    }
    void DrawLabel(Graphics g,string title,RectangleF rect,Color color)
    {
        if (title.Length==0) return;
        using var path=Rounded(rect,4); using var fill=new SolidBrush(Paper); using var border=new Pen(Tint(color,.5f));
        using var ink=new SolidBrush(color);
        g.FillPath(fill,path); g.DrawPath(border,path); g.DrawString(title,smallFont,ink,rect,centered);
    }
    void DrawBoundaries(Graphics g,RectangleF view)
    {
        foreach (var f in frames.AsEnumerable().Reverse())
        {
            if (!view.IntersectsWith(RectangleF.Union(f.Area,f.Label))) continue;
            using var path=Rounded(f.Area,9);
            using var fill=new SolidBrush(Color.FromArgb(16,f.Tone));
            using var pen=new Pen(f.Item.Id==objectId?Green:f.Tone,f.Item.Id==objectId?2:1.2f) { DashStyle=DashStyle.Dash };
            g.FillPath(fill,path); g.DrawPath(pen,path);
            if (!(objectId==f.Item.Id && objectEditor is not null)) DrawLabel(g,f.Item.Title,f.Label,Ink);
        }
    }
    void DrawRelations(Graphics g,RectangleF view)
    {
        foreach (var a in arcs)
        {
            using var path=PathFor(a.Curve);
            var c=a.Curve;
            bool active=a.Item.Id==objectId;
            if (!active && !RectangleF.Inflate(RectangleF.Union(path.GetBounds(),a.Label),6,6).IntersectsWith(view)) continue;
            using var arrow=new AdjustableArrowCap(5,5,false);
            using var pen=new Pen(active?Green:Purple,active?2f:1.5f) { DashStyle=DashStyle.Dash,CustomEndCap=arrow };
            g.DrawPath(pen,path);
            if (active)
            {
                using var guide=new Pen(Tint(Green,.48f),1/ScaleFactor) { DashStyle=DashStyle.Dot };
                g.DrawLine(guide,c.Start,c.First); g.DrawLine(guide,c.End,c.Second);
                DrawHandle(g,c.First); DrawHandle(g,c.Second);
            }
            if (!(active && objectEditor is not null)) DrawLabel(g,a.Item.Title,a.Label,Purple);
        }
        if (relationFrom is not null && boxes.TryGetValue(relationFrom,out var box))
        {
            using var guide=new Pen(Purple,1.4f) { DashStyle=DashStyle.Dash };
            g.DrawLine(guide,MidX(box),MidY(box),hoverWorld.X,hoverWorld.Y);
        }
    }

    MapAnnotation? ActiveObject()
    {
        if (objectId is null) return null;
        if (invalidScene && IsHandleCreated) { using var g=CreateGraphics(); LayoutIfNeeded(g); }
        return (MapAnnotation?)frames.FirstOrDefault(f=>f.Item.Id==objectId)?.Item ?? arcs.FirstOrDefault(a=>a.Item.Id==objectId)?.Item;
    }
    RectangleF? ActiveLabel() => frames.FirstOrDefault(f=>f.Item.Id==objectId)?.Label ?? arcs.FirstOrDefault(a=>a.Item.Id==objectId)?.Label;
    string[] SelectedTopics() => extraTopics.Append(selected).Distinct().ToArray();
    public void ClearObjectSelection()
    {
        CancelGesture();
        objectId=null; imageId=null; extraTopics.Clear(); Invalidate();
    }
    void PickTopic(Box b,MouseEventArgs e)
    {
        if (relationFrom is not null) { Connect(relationFrom,b.Topic.Id); return; }
        objectId=null; imageId=null;
        bool multi=(ModifierKeys & (Keys.Control|Keys.Shift))!=0;
        if (multi)
        {
            if ((ModifierKeys&Keys.Shift)!=0 && sheet is not null)
            {
                var row=sheet.Find(selected);
                var siblings=row.Parent?.Children(row.Group);
                int i=siblings?.FindIndex(t=>t.Id==selected)??-1, j=siblings?.FindIndex(t=>t.Id==b.Topic.Id)??-1;
                if (i>=0 && j>=0)
                    foreach (var t in siblings!.Skip(Math.Min(i,j)).Take(Math.Abs(i-j)+1)) extraTopics.Add(t.Id);
            }
            extraTopics.Add(selected);
            if (extraTopics.Contains(b.Topic.Id) && (ModifierKeys&Keys.Shift)==0 && extraTopics.Count>1)
            {
                extraTopics.Remove(b.Topic.Id);
                if (selected==b.Topic.Id) Selected?.Invoke(extraTopics.Last());
                Invalidate(); return;
            }
        }
        else extraTopics.Clear();
        Selected?.Invoke(b.Topic.Id);
        if (!multi && ImageArea(b) is { } img && img.Contains(World(e.Location))) SelectImage(b.Topic.Id);
        Invalidate();
    }

    public void AddBoundary()
    {
        if (sheet is null) return;
        var ids=SelectedTopics();
        Boundary? item=null;
        if (Edit?.Invoke(()=>item=sheet.AddBoundary(ids))!=true || item is null) return;
        SelectAnnotation(item.Id); RenameObject();
    }
    public void AddRelationship()
    {
        if (sheet is null) return;
        var ids=SelectedTopics();
        if (ids.Length>2) { Feedback?.Invoke("请选择两个要关联的主题"); return; }
        if (ids.Length==2) { Connect(ids[0],ids[1]); return; }
        ClearObjectSelection();
        relationFrom=selected; Cursor=Cursors.Cross;
        if (boxes.TryGetValue(selected,out var b)) hoverWorld=new(MidX(b),MidY(b));
        Focus(); Feedback?.Invoke("点击要关联的另一个主题，Esc 取消"); Invalidate();
    }
    void Connect(string from,string to)
    {
        if (sheet is null || from==to) return;
        relationFrom=null; Cursor=Cursors.Default;
        Relationship? item=sheet.Relationships.FirstOrDefault(r=>r.From==from && r.To==to || r.From==to && r.To==from);
        if (item is null && Edit?.Invoke(()=>item=sheet.Connect(from,to))!=true) return;
        if (item is null) return;
        SelectAnnotation(item.Id); RenameObject();
    }
    void SelectAnnotation(string id)
    {
        objectId=id; imageId=null; extraTopics.Clear(); Focus(); Invalidate();
    }
    public bool DeleteObject()
    {
        if (imageId is { } id && sheet is not null)
        {
            Edit?.Invoke(()=>sheet.Find(id).Topic.RemoveImage()); imageId=null; Invalidate(); return true;
        }
        if (ActiveObject() is not { } annotation) return false;
        Edit?.Invoke(annotation.Remove); objectId=null; Invalidate(); return true;
    }

    public bool RenameSelectedObject()
    {
        if (ActiveObject() is null) return false;
        RenameObject(); return true;
    }
    void RenameObject()
    {
        if (objectEditor is not null || !IsHandleCreated) return;
        using (var g=CreateGraphics()) LayoutIfNeeded(g);
        if (ActiveObject() is not { } annotation || ActiveLabel() is not { } label) return;
        var field=new InlineTitle { Text=annotation.Title, TextAlign=HorizontalAlignment.Center, AccessibleName=annotation is Boundary?"外框名称":"关联线名称" };
        objectEditor=field; Controls.Add(field);
        var center=ScreenPoint(new(label.X+label.Width/2,label.Y+label.Height/2));
        void Position()
        {
            int w=Math.Min(Math.Max(48,Width-12),Math.Max(78,TextRenderer.MeasureText(field.Text+"  ",field.Font).Width+10));
            field.Bounds=new(Math.Clamp((int)center.X-w/2,0,Math.Max(0,Width-w)),Math.Clamp((int)center.Y-field.PreferredHeight/2,0,Math.Max(0,Height-field.PreferredHeight)),w,field.PreferredHeight);
        }
        Position();
        field.TextChanged+=(_,_)=>Position();
        field.KeyDown+=(_,e)=>{
            if (!field.Composing && e.KeyCode is Keys.Enter or Keys.Escape)
            { e.SuppressKeyPress=true; FinishObjectTitle(e.KeyCode==Keys.Enter); Focus(); }
        };
        field.LostFocus+=(_,_)=>FinishObjectTitle(true);
        field.SelectAll(); field.Focus(); Invalidate();
    }
    void FinishObjectTitle(bool commit)
    {
        if (objectEditor is not { } field) return;
        var annotation=ActiveObject(); var title=field.Text.Trim();
        objectEditor=null; Controls.Remove(field); field.Dispose();
        if (commit && annotation is not null && annotation.Title!=title) Edit?.Invoke(()=>annotation.Title=title);
        Invalidate();
    }
}
