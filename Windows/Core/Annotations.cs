using System.Drawing;
using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;

namespace Mozhi.Core;

public class MapAnnotation : MapItem
{
    internal MapAnnotation(JsonObject json) : base(json) { }
    internal MapAnnotation(XElement xml) : base(xml) { }

    public void Remove()
    {
        if (Json?.Parent is JsonArray list) list.Remove(Json);
        else Xml!.Remove();
    }
}

public sealed class Boundary : MapAnnotation
{
    internal Boundary(JsonObject json) : base(json) { }
    internal Boundary(XElement xml) : base(xml) { }
    public (int First, int Last)? Range
    {
        get
        {
            var pair = Attribute("range").Trim('(',')').Split(',');
            return pair.Length == 2 && int.TryParse(pair[0],out int a) && int.TryParse(pair[1],out int b) && a >= 0 && b >= a ? (a,b) : null;
        }
    }
}

public readonly record struct CurveHandles(PointF First, PointF Second);

public sealed class Relationship : MapAnnotation
{
    internal Relationship(JsonObject json) : base(json) { }
    internal Relationship(XElement xml) : base(xml) { }
    public string From => Attribute(Json is null ? "end1" : "end1Id");
    public string To => Attribute(Json is null ? "end2" : "end2Id");
    public PointF? GetHandle(int index)
    {
        string? x, y;
        if (Json is not null)
        {
            var point = Json["controlPoints"] switch { JsonObject obj => obj[index.ToString(CultureInfo.InvariantCulture)],
                JsonArray list when index < list.Count => list[index], _ => null };
            x = point?["x"]?.ToString(); y = point?["y"]?.ToString();
        }
        else { x = Attribute($"mozhi-control-{index}-x"); y = Attribute($"mozhi-control-{index}-y"); }
        return float.TryParse(x,CultureInfo.InvariantCulture,out var a) && float.TryParse(y,CultureInfo.InvariantCulture,out var b) &&
            float.IsFinite(a) && float.IsFinite(b) && Math.Abs(a)<100_000 && Math.Abs(b)<100_000 ? new PointF(a,b) : null;
    }
    public void SetHandles(CurveHandles value)
    {
        var points = new[] { value.First,value.Second };
        if (points.Any(p=>!float.IsFinite(p.X) || !float.IsFinite(p.Y) || Math.Abs(p.X)>=100_000 || Math.Abs(p.Y)>=100_000))
            throw new InvalidDataException("关联线控制点超出范围。");
        for (int i=0; i<2; i++)
        {
            var p = points[i];
            if (Json is null)
            {
                SetAttribute($"mozhi-control-{i}-x",p.X.ToString("R",CultureInfo.InvariantCulture));
                SetAttribute($"mozhi-control-{i}-y",p.Y.ToString("R",CultureInfo.InvariantCulture));
            }
            else
            {
                JsonObject point;
                if (Json["controlPoints"] is JsonArray array)
                {
                    while (array.Count <= i) array.Add(new JsonObject());
                    if (array[i] is not JsonObject existing) array[i] = point = new JsonObject(); else point = existing;
                }
                else
                {
                    if (Json["controlPoints"] is not JsonObject obj) Json["controlPoints"] = obj = new JsonObject();
                    var key = i.ToString(CultureInfo.InvariantCulture);
                    if (obj[key] is not JsonObject existing) obj[key] = point = new JsonObject(); else point = existing;
                }
                point["x"] = p.X; point["y"] = p.Y;
            }
        }
    }
}

public sealed partial class Topic
{
    public IEnumerable<Boundary> Boundaries => Json is not null
        ? (Json["boundaries"] as JsonArray)?.OfType<JsonObject>().Select(x=>new Boundary(x)) ?? []
        : Child(Xml,"boundaries")?.Elements().Where(e=>e.Name.LocalName=="boundary").Select(e=>new Boundary(e)) ?? [];

    internal Boundary AddBoundary(int first, int last, string title)
    {
        Boundary record;
        if (Json is not null)
        {
            if (Json["boundaries"] is not JsonArray list) Json["boundaries"] = list = new JsonArray();
            var item = Record("boundary",title); list.Add(item); record = new(item);
        }
        else
        {
            var item = Record(Xml!.Name.Namespace,"boundary",title); Ensure(Xml,"boundaries").Add(item); record = new(item);
        }
        record.SetAttribute("range",$"({first},{last})");
        return record;
    }
}
public sealed partial class Sheet
{
    public IEnumerable<Relationship> Relationships => Json is not null
        ? (Json["relationships"] as JsonArray)?.OfType<JsonObject>().Select(x=>new Relationship(x)) ?? []
        : Child(Xml,"relationships")?.Elements().Where(e=>e.Name.LocalName=="relationship").Select(e=>new Relationship(e)) ?? [];

    public Boundary AddBoundary(IEnumerable<string> topicIds, string title = "")
    {
        var ids = topicIds.ToHashSet();
        var rows = Walk().ToDictionary(r=>r.Topic.Id);
        if (ids.Count == 0 || ids.Contains(Root.Id) || ids.Any(id=>!rows.ContainsKey(id))) throw new ArgumentException("请选择同一父主题下的连续子主题。");
        bool AncestorSelected(TopicRow row)
        {
            for (var p = row.Parent; p is not null; p = rows[p.Id].Parent) if (ids.Contains(p.Id)) return true;
            return false;
        }
        var selected = ids.Select(id=>rows[id]).Where(r=>!AncestorSelected(r)).ToList();
        var parent = selected[0].Parent!;
        if (selected.Any(r=>r.Group!="attached" || r.Parent?.Id!=parent.Id)) throw new ArgumentException("外框只能包含同一父主题下的连续子主题。");
        var indices = parent.Children().Select((t,i)=>(t.Id,i)).Where(x=>ids.Contains(x.Id)).Select(x=>x.i).ToList();
        if (indices[^1]-indices[0]+1 != indices.Count) throw new ArgumentException("选中的主题在同级列表中不连续。");
        return parent.AddBoundary(indices[0],indices[^1],title);
    }

    public Relationship Connect(string from, string to)
    {
        if (from == to) throw new ArgumentException("请选择两个不同的主题。");
        Find(from); Find(to);
        var existing = Relationships.FirstOrDefault(r=>r.From==from && r.To==to || r.From==to && r.To==from);
        if (existing is not null) return existing;
        if (Json is not null)
        {
            if (Json["relationships"] is not JsonArray list) Json["relationships"] = list = new JsonArray();
            var item = Record("relationship",""); item["end1Id"] = from; item["end2Id"] = to; list.Add(item);
            return new(item);
        }
        var xml = Record(Xml!.Name.Namespace,"relationship","");
        xml.SetAttributeValue("end1",from); xml.SetAttributeValue("end2",to);
        Ensure(Xml,"relationships").Add(xml);
        return new(xml);
    }
}

public readonly record struct RelationCurve(PointF Start,PointF First,PointF Second,PointF End,CurveHandles Handles)
{
    public static RelationCurve Between(RectangleF source,RectangleF target,int side,PointF? first=null,PointF? second=null)
    {
        static PointF Center(RectangleF r) => new(r.X+r.Width/2,r.Y+r.Height/2);
        static PointF Anchor(RectangleF r,PointF center,PointF d)
        {
            float norm = Math.Max(.001f,Math.Max(Math.Abs(d.X)/Math.Max(1,r.Width/2),Math.Abs(d.Y)/Math.Max(1,r.Height/2)));
            return new(center.X+d.X/norm,center.Y+d.Y/norm);
        }
        var a=Center(source); var b=Center(target);
        float dx=b.X-a.X, dy=b.Y-a.Y;
        if (Math.Abs(dx)<38)
        {
            float bulge=Math.Clamp(Math.Abs(dy)*.63f+40,65,160)*side;
            first??=new(bulge,dy*.19f); second??=new(bulge,-dy*.19f);
        }
        else
        {
            float lift=Math.Clamp(Math.Abs(dx)*.19f+22,58,138);
            first??=new(dx*.23f,-lift+Math.Min(0,dy)*.36f); second??=new(-dx*.23f,-lift-Math.Max(0,dy)*.36f);
        }
        var c=first.Value; var d=second.Value;
        return new(Anchor(source,a,c),new(a.X+c.X,a.Y+c.Y),new(b.X+d.X,b.Y+d.Y),Anchor(target,b,d),new(c,d));
    }

    public PointF Middle => new((Start.X+3*First.X+3*Second.X+End.X)/8,(Start.Y+3*First.Y+3*Second.Y+End.Y)/8);
}
