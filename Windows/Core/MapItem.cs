using System.Drawing;
using System.Globalization;
using System.Text.Json.Nodes;
using System.Xml.Linq;

namespace Mozhi.Core;

// Edit the original JSON or XML tree so attributes, styles and richer content survive a round trip.
public class MapItem
{
    internal JsonObject? Json { get; }
    internal XElement? Xml { get; }
    internal MapItem(JsonObject obj) => Json = obj;
    internal MapItem(XElement elem) => Xml = elem;

    internal static XElement? Child(XElement? elem, string name) => elem?.Elements().FirstOrDefault(e => e.Name.LocalName == name);
    internal static XElement Ensure(XElement elem, string name)
    {
        if (Child(elem, name) is { } found) return found;
        var child = new XElement(elem.Name.Namespace + name);
        elem.Add(child);
        return child;
    }

    static XName XmlName(string name) => name switch {
        "href" => XName.Get("href", "http://www.w3.org/1999/xlink"), "structureClass" => "structure-class",
        "mozhiRightTopicCount" => "mozhi-right-topic-count", _ => XName.Get(name)
    };
    internal string Attribute(string name) => Json is not null ? Json[name]?.ToString() ?? ""
        : Xml!.Attribute(XmlName(name))?.Value ?? "";

    internal void SetAttribute(string name, string? value)
    {
        if (Json is not null)
        {
            if (value is null) Json.Remove(name);
            else Json[name] = value;
        }
        else Xml!.SetAttributeValue(XmlName(name), value);
    }

    public string Id => Attribute("id");
    internal (int First, int Last)? TopicRange
    {
        get
        {
            var pair = Attribute("range").Trim('(', ')').Split(',');
            return pair.Length == 2 && int.TryParse(pair[0], out int first) && int.TryParse(pair[1], out int last) &&
                   first >= 0 && last >= first ? (first, last) : null;
        }
    }
    public string Title
    {
        get => Json is null ? Child(Xml, "title")?.Value ?? "" : Json["title"]?.ToString() ?? "";
        set
        {
            if (Json is not null) Json["title"] = value;
            else Ensure(Xml!, "title").Value = value;
        }
    }

    internal static string NewId() => Guid.NewGuid().ToString("N");
    internal static JsonObject Record(string type, string title) =>
        new() { ["id"] = NewId(), ["class"] = type, ["title"] = title };
    internal static XElement Record(XNamespace ns, string type, string title) =>
        new(ns + type, new XAttribute("id", NewId()), new XElement(ns + "title", title));
}

public sealed partial class Sheet : MapItem
{
    internal Sheet(JsonObject obj) : base(obj) { }
    internal Sheet(XElement elem) : base(elem) { }
    public Topic Root => Json is not null
        ? new Topic(Json["rootTopic"] as JsonObject ?? throw new InvalidDataException("画布缺少中心主题。"))
        : new Topic(Child(Xml, "topic") ?? throw new InvalidDataException("画布缺少中心主题。"));

    public IEnumerable<TopicRow> Walk(Topic? start = null, int maxDepth = 192)
    {
        var todo = new Stack<TopicRow>();
        todo.Push(new(start ?? Root, null, "root", 0));
        while (todo.TryPop(out var row))
        {
            yield return row;
            if (row.Depth < maxDepth)
                foreach (var (group, child) in row.Topic.AllChildren().Reverse())
                    todo.Push(new(child, row.Topic, group, row.Depth + 1));
        }
    }

    public TopicRow Find(string id) => Walk().FirstOrDefault(r => r.Topic.Id == id)
        ?? throw new InvalidDataException("找不到指定主题。");
}

public record TopicRow(Topic Topic, Topic? Parent, string Group, int Depth);

public sealed partial class Topic : MapItem
{
    internal Topic(JsonObject obj) : base(obj) { }
    internal Topic(XElement elem) : base(elem) { }
    public bool Folded { get => Attribute("branch") == "folded"; set => SetAttribute("branch", value ? "folded" : null); }
    public PointF? Position
    {
        get
        {
            var json = Json?["position"] as JsonObject;
            var xml = Child(Xml, "position");
            string? Read(string axis) => json?[axis]?.ToString() ?? (string?)xml?.Attribute(Svg + axis) ?? (string?)xml?.Attribute(axis);
            return float.TryParse(Read("x"), CultureInfo.InvariantCulture, out var x) &&
                   float.TryParse(Read("y"), CultureInfo.InvariantCulture, out var y) &&
                   Math.Abs(x) < 100_000 && Math.Abs(y) < 100_000 ? new PointF(x, y) : null;
        }
    }

    public void SetPosition(PointF point)
    {
        if (!(Math.Abs(point.X) < 100_000 && Math.Abs(point.Y) < 100_000))
            throw new InvalidDataException("自由主题的位置超出画布范围。");
        if (Json is not null)
        {
            if (Json["position"] is not JsonObject position) Json["position"] = position = new();
            position["x"] = point.X;
            position["y"] = point.Y;
        }
        else
        {
            var position = Ensure(Xml!, "position");
            var root = Xml!.Document!.Root!;
            if (root.GetPrefixOfNamespace(Svg) is null) root.SetAttributeValue(XNamespace.Xmlns + "svg", Svg.NamespaceName);
            position.SetAttributeValue(Svg + "x", point.X.ToString("R", CultureInfo.InvariantCulture));
            position.SetAttributeValue(Svg + "y", point.Y.ToString("R", CultureInfo.InvariantCulture));
        }
    }

    public string Layout { get => Attribute("structureClass"); set => SetAttribute("structureClass", value); }
    public bool BalancedLayout => Layout is not ("org.xmind.ui.logic.left" or "org.xmind.ui.logic.right" or "org.xmind.ui.org-chart.down"
        or "org.xmind.ui.timeline.horizontal" or "org.xmind.ui.timeline.horizontal.up" or "org.xmind.ui.timeline.horizontal.down");
    public int RightCount(int count) => int.TryParse(Attribute("mozhiRightTopicCount"), out var n) ? Math.Clamp(n, 0, count) : (count + 1) / 2;
    internal void SetRightCount(int count)
    {
        if (count == (Children().Count + 1) / 2) SetAttribute("mozhiRightTopicCount", null);
        else if (Json is not null) Json["mozhiRightTopicCount"] = count;
        else SetAttribute("mozhiRightTopicCount", count.ToString(CultureInfo.InvariantCulture));
    }
    internal void ClearPosition()
    {
        if (Json is not null) Json.Remove("position");
        else Child(Xml, "position")?.Remove();
    }
    public string Link { get => Attribute("href"); set => SetAttribute("href", string.IsNullOrEmpty(value) ? null : value); }
    public static string? EmbeddedPath(string? link)
    {
        if (link is null || !(link.StartsWith("xap:resources/") || link.StartsWith("xap:attachments/"))) return null;
        return link[4..];
    }

    public (string Path, float Width, float Height)? Image
    {
        get
        {
            string? src, width, height;
            if (Json is not null)
            {
                if (Json["image"] is not JsonObject img) return null;
                src = img["src"]?.ToString(); width = img["width"]?.ToString(); height = img["height"]?.ToString();
            }
            else
            {
                if (Child(Xml,"img") is not { } img) return null;
                string? Attr(string n) => img.Attributes().FirstOrDefault(a=>a.Name.LocalName==n)?.Value;
                src = Attr("src"); width = Attr("width"); height = Attr("height");
            }
            if (EmbeddedPath(src) is not { } path) return null;
            static float Dimension(string? value,float fallback) =>
                float.TryParse(value,System.Globalization.CultureInfo.InvariantCulture,out var n) && float.IsFinite(n) && n>0 ? n : fallback;
            return (path,Dimension(width,180),Dimension(height,120));
        }
    }
    public void ReplaceLink(string value)
    {
        if (value == Link) return;
        if (EmbeddedPath(Link) is not null)
        {
            var oldLink = Link;
            Insert(Path.GetFileName(Uri.UnescapeDataString(oldLink[4..]))).Link = oldLink;
        }
        Link = value;
    }

    public static bool SupportedLink(string value) => value.Length == 0 || (value.StartsWith("xmind:#") && value.Length > 7)
        || (Uri.TryCreate(value, UriKind.Absolute, out var uri) && (uri.Scheme is "http" or "https" || (uri.IsFile && !uri.IsUnc)));

    public string[] Labels
    {
        get => Json is not null
            ? (Json["labels"] as JsonArray)?.Select(x => x?.ToString() ?? "").ToArray() ?? []
            : Child(Xml, "labels")?.Elements().Where(x => x.Name.LocalName == "label").Select(x => x.Value).ToArray() ?? [];
        set
        {
            var labels = value.Select(x => x.Trim()).Where(x => x.Length != 0).Distinct().ToArray();
            if (Labels.SequenceEqual(labels)) return;
            if (Json is not null)
            {
                if (labels.Length == 0) Json.Remove("labels");
                else Json["labels"] = new JsonArray(labels.Select(x => (JsonNode?)JsonValue.Create(x)).ToArray());
            }
            else
            {
                var container = Ensure(Xml!, "labels");
                container.Elements().Where(x => x.Name.LocalName == "label").Remove();
                foreach (var label in labels) container.Add(new XElement(Xml!.Name.Namespace + "label", label));
                if (!container.HasElements) container.Remove();
            }
        }
    }

    internal string? StoredPlainNote => Json is null ? Child(Child(Xml, "notes"), "plain")?.Value
        : ((Json["notes"] as JsonObject)?["plain"] as JsonObject)?["content"] is JsonValue text ? text.ToString() : null;

    public string Notes
    {
        get
        {
            if (StoredPlainNote is { } plain) return plain;
            if (Json is null) return Child(Child(Xml, "notes"), "html")?.Value ?? "";
            var data = Json["notes"] as JsonObject;
            if ((data?["ops"] as JsonObject)?["ops"] is JsonArray ops)
                return string.Concat(ops.OfType<JsonObject>().Select(op => op["insert"] is JsonValue v ? v.ToString() : "")).TrimEnd('\n');
            if (data?["html"] is JsonObject html && html["content"] is JsonObject body && body["paragraphs"] is JsonArray paragraphs)
            {
                static string SpanText(JsonNode? node) => node is JsonObject span
                    ? span["spans"] is JsonArray children ? string.Concat(children.Select(SpanText)) : span["text"]?.ToString() ?? ""
                    : "";
                return string.Join("\n", paragraphs.Select(SpanText));
            }
            return "";
        }
        set
        {
            if (Notes == value) return;
            if (Json is not null)
            {
                var notes = Json["notes"] as JsonObject;
                if (notes is null) Json["notes"] = notes = new JsonObject();
                foreach (var key in new[] { "html", "ops", "realHTML", "plain" }) notes.Remove(key);
                if (value.Length != 0) notes["plain"] = new JsonObject { ["content"] = value };
                if (notes.Count == 0) Json.Remove("notes");
            }
            else
            {
                var notes = Ensure(Xml!, "notes");
                notes.Elements().Where(x => x.Name.LocalName is "html" or "plain").Remove();
                if (value.Length != 0) Ensure(notes, "plain").Value = value;
                if (!notes.HasElements) notes.Remove();
            }
        }
    }

    public bool HasRichNotes => Json is not null ? Json["notes"] is JsonObject notes && (notes.ContainsKey("html") || notes.ContainsKey("ops") || notes.ContainsKey("realHTML"))
        : Child(Child(Xml, "notes"), "html") is not null;
    public IEnumerable<(string Group, Topic Child)> AllChildren()
    {
        if (Json is not null)
        {
            if (Json["children"] is JsonObject groups)
                foreach (var (group, value) in groups)
                    if (value is JsonArray list)
                        foreach (var obj in list.OfType<JsonObject>()) yield return (group, new Topic(obj));
        }
        else if (Child(Xml, "children") is { } container)
            foreach (var list in container.Elements().Where(e => e.Name.LocalName == "topics"))
                foreach (var item in list.Elements().Where(e => e.Name.LocalName == "topic"))
                    yield return ((string?)list.Attribute("type") ?? "attached", new Topic(item));
    }
    public List<Topic> Children(string group = "attached") => AllChildren().Where(x => x.Group == group).Select(x => x.Child).ToList();

    public Topic Insert(string title, Topic? after = null, string group = "attached")
    {
        var item = Json is not null ? new Topic(Record("topic", title)) : new Topic(Record(Xml!.Name.Namespace, "topic", title));
        var children = Children(group);
        int index = after is null ? children.Count : children.FindIndex(t => t.Id == after.Id) + 1;
        InsertExisting(item, group, index, updateRanges: true);
        return item;
    }

    internal void InsertExisting(Topic item, string group, int index, bool updateRanges)
    {
        if (updateRanges && group == "attached") UpdateRanges(index, false);
        if (Json is not null)
        {
            if (Json["children"] is not JsonObject groups) Json["children"] = groups = new JsonObject();
            if (groups[group] is not JsonArray array) groups[group] = array = new JsonArray();
            array.Insert(index, item.Json!);
            return;
        }
        var children = Ensure(Xml!, "children");
        var list = children.Elements().FirstOrDefault(e => e.Name.LocalName == "topics" && ((string?)e.Attribute("type") ?? "attached") == group);
        if (list is null) children.Add(list = new XElement(Xml!.Name.Namespace + "topics", new XAttribute("type", group)));
        var next = list.Elements().Where(e => e.Name.LocalName == "topic").ElementAtOrDefault(index);
        if (next is null) list.Add(item.Xml!);
        else next.AddBeforeSelf(item.Xml!);
    }

    internal void Detach()
    {
        if (Json?.Parent is JsonArray array) array.Remove(Json);
        else Xml!.Remove();
    }

    IEnumerable<MapItem> Decorations(string container, string name) => Json is not null
        ? (Json[container] as JsonArray)?.OfType<JsonObject>().Select(x => new MapItem(x)) ?? []
        : Child(Xml, container)?.Elements().Where(x => x.Name.LocalName == name).Select(x => new MapItem(x)) ?? [];

    internal IEnumerable<string> SummaryTopicsCoveringOnly(int index)
    {
        foreach (var item in Decorations("summaries", "summary"))
        {
            if (item.TopicRange != (index, index)) continue;
            string id = item.Attribute("topicId");
            yield return id.Length == 0 ? item.Attribute("topic-id") : id;
        }
    }

    internal void UpdateRanges(int index, bool deleting, int? movedTo = null)
    {
        foreach (var (container, name) in new[] { ("boundaries", "boundary"), ("summaries", "summary") })
        {
            foreach (var item in Decorations(container, name).ToArray())
            {
                if (item.TopicRange is not { } range) continue;
                var (first, last) = range;
                if (movedTo is int to)
                {
                    if (last >= Children().Count) continue;
                    int Remap(int i)
                    {
                        if (i == index) return to;
                        if (i > index && i <= to) return i - 1;
                        if (i >= to && i < index) return i + 1;
                        return i;
                    }
                    var remapped = Enumerable.Range(first, last - first + 1).Select(Remap);
                    item.SetAttribute("range", $"({remapped.Min()},{remapped.Max()})");
                    continue;
                }
                if (index > last) continue;
                int delta = deleting ? -1 : 1;
                if (index < first || (!deleting && index == first)) first += delta;
                last += delta;
                if (last >= first) item.SetAttribute("range", $"({first},{last})");
                else
                {
                    var target = item.Attribute("topicId");
                    if (target == "") target = item.Attribute("topic-id");
                    if (name == "summary") Children("summary").FirstOrDefault(t => t.Id == target)?.Detach();
                    if (item.Json?.Parent is JsonArray array) array.Remove(item.Json);
                    else item.Xml!.Remove();
                }
            }
        }
    }
}
