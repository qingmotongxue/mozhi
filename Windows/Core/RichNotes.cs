using System.Text.Json.Nodes;
using System.Xml;
using System.Xml.Linq;

namespace Mozhi.Core;

public record NoteStyle(bool Bold = false, bool Italic = false, bool Underline = false, string? Link = null)
{
    public static string? WebLink(string? value) =>
        Uri.TryCreate(value, UriKind.Absolute, out var uri) && uri.Scheme is "https" or "http" && uri.Host.Length != 0 ? value : null;
}
public record NoteRun(string Text, NoteStyle Style);

public sealed class NoteLine
{
    public string? ListKind { get; set; }
    public List<NoteRun> Runs { get; } = [];
    public void Append(string text, NoteStyle style)
    {
        if (text.Length == 0) return;
        if (Runs.Count > 0 && Runs[^1].Style == style) Runs[^1] = new(Runs[^1].Text + text, style);
        else Runs.Add(new(text, style));
    }
}

public sealed class RichNote
{
    public List<NoteLine> Lines { get; } = [];
    public static RichNote FromText(string value)
    {
        var note = new RichNote();
        foreach (var text in value.ReplaceLineEndings("\n").Split('\n'))
        {
            var line = new NoteLine();
            line.Append(text, new NoteStyle());
            note.Lines.Add(line);
        }
        return note;
    }
    internal IEnumerable<(NoteLine Line, string Prefix)> WithPrefixes()
    {
        int number = 0;
        foreach (var line in Lines)
        {
            number = line.ListKind == "ordered" ? number + 1 : 0;
            yield return (line, line.ListKind == "bullet" ? "• " : number > 0 ? $"{number}. " : "");
        }
    }
    public string PlainText => string.Join("\n", WithPrefixes().Select(x => x.Prefix + string.Concat(x.Line.Runs.Select(r => r.Text))));
    public bool SameAs(RichNote other) => Lines.Count == other.Lines.Count &&
        Lines.Zip(other.Lines).All(pair => pair.First.ListKind == pair.Second.ListKind && pair.First.Runs.SequenceEqual(pair.Second.Runs));

    internal static RichNote FromOps(JsonArray ops)
    {
        var note = new RichNote();
        var line = new NoteLine();
        foreach (var op in ops.OfType<JsonObject>())
        {
            if (op["insert"] is not JsonValue value || !value.TryGetValue<string>(out var text)) continue;
            var a = op["attributes"] as JsonObject;
            bool Flag(string key) => a?[key] is JsonValue v && v.TryGetValue<bool>(out var on) && on;
            var style = new NoteStyle(Flag("bold"), Flag("italic"), Flag("underline"), NoteStyle.WebLink(a?["link"]?.ToString()));
            var parts = text.ReplaceLineEndings("\n").Split('\n');
            for (int i=0; i<parts.Length; i++)
            {
                line.Append(parts[i],style);
                if (i == parts.Length-1) break;
                line.ListKind = a?["list"]?.ToString() is "ordered" or "bullet" ? a["list"]!.ToString() : null;
                note.Lines.Add(line);
                line = new();
            }
        }
        if (line.Runs.Count != 0 || note.Lines.Count == 0) note.Lines.Add(line);
        return note;
    }

    internal static RichNote FromSpans(JsonArray paragraphs)
    {
        var note = new RichNote();
        foreach (var p in paragraphs.OfType<JsonObject>())
        {
            var line = new NoteLine(); note.Lines.Add(line);
            void Visit(JsonObject span, NoteStyle inherited)
            {
                var properties = span["style"]?["properties"] as JsonObject;
                string? Css(string key) => (properties?["fo:" + key] ?? properties?[key])?.ToString();
                var style = new NoteStyle(inherited.Bold || Css("font-weight") == "bold", inherited.Italic || Css("font-style") == "italic",
                    inherited.Underline || Css("text-decoration") == "underline", NoteStyle.WebLink(span["href"]?.ToString()) ?? inherited.Link);
                if (span["spans"] is JsonArray children) foreach (var s in children.OfType<JsonObject>()) Visit(s,style);
                else if (span["text"] is JsonValue value) line.Append(value.ToString(),style);
            }
            if (p["spans"] is JsonArray spans) foreach (var span in spans.OfType<JsonObject>()) Visit(span,new());
        }
        return note;
    }

    internal static RichNote FromHtml(XElement root)
    {
        var note = new RichNote();
        NoteLine? line = null;
        void Visit(XNode node, NoteStyle style, string? listKind)
        {
            if (node is XText text)
            {
                bool betweenBlocks=text.Parent?.Elements().Any(e=>e.Name.LocalName is "p" or "div" or "li" or "ol" or "ul")==true;
                if ((line is null || betweenBlocks || text.Parent?.Name.LocalName is "html" or "body" or "ol" or "ul") && string.IsNullOrWhiteSpace(text.Value)) return;
                if (line is null) { line = new(); note.Lines.Add(line); }
                line.Append(text.Value,style); return;
            }
            if (node is not XElement elem) return;
            string tag = elem.Name.LocalName.ToLowerInvariant();
            if (tag is "head" or "script" or "style") return;
            bool inListItem=elem.Ancestors().Any(e=>e.Name.LocalName=="li");
            bool wrapsParagraph=tag=="li" && elem.Elements().FirstOrDefault()?.Name.LocalName is "p" or "div" &&
                !elem.Nodes().TakeWhile(n=>n is not XElement).OfType<XText>().Any(t=>!string.IsNullOrWhiteSpace(t.Value));
            if (tag is "p" or "br" || tag=="li" && !wrapsParagraph ||
                tag=="div" && !elem.Elements().Any(e=>e.Name.LocalName is "p" or "ul" or "ol" or "div"))
            {
                line=new() { ListKind=tag=="li" || inListItem?listKind:null };
                note.Lines.Add(line);
            }
            var css = ((string?)elem.Attribute("style") ?? "").Split(';')
                .Select(s => s.Split(':',2)).Where(x => x.Length==2);
            bool Is(string name,string val) => css.Any(x=>x[0].Trim().Equals(name,StringComparison.OrdinalIgnoreCase) && x[1].Trim().Equals(val,StringComparison.OrdinalIgnoreCase));
            style = new(style.Bold || tag is "b" or "strong" || Is("font-weight","bold"),
                style.Italic || tag is "i" or "em" || Is("font-style","italic"),
                style.Underline || tag=="u" || Is("text-decoration","underline"),
                tag=="a" ? NoteStyle.WebLink(elem.Attributes().FirstOrDefault(a=>a.Name.LocalName=="href")?.Value) : style.Link);
            foreach (var child in elem.Nodes()) Visit(child,style,tag=="ol"?"ordered":tag=="ul"?"bullet":listKind);
        }
        Visit(root,new(),null);
        return note;
    }

    internal void WriteModern(JsonObject notes)
    {
        JsonArray ops = [], paragraphs = [];
        foreach (var (line,prefix) in WithPrefixes())
        {
            JsonArray spans = [];
            if (prefix.Length != 0) spans.Add(new JsonObject { ["text"] = prefix });
            foreach (var run in line.Runs)
            {
                JsonObject attrs = [], css = [];
                if (run.Style.Bold) { attrs["bold"] = true; css["fo:font-weight"] = "bold"; }
                if (run.Style.Italic) { attrs["italic"] = true; css["fo:font-style"] = "italic"; }
                if (run.Style.Underline) { attrs["underline"] = true; css["fo:text-decoration"] = "underline"; }
                JsonObject span = new() { ["text"] = run.Text };
                if (css.Count != 0) span["style"] = new JsonObject { ["properties"] = css };
                if (NoteStyle.WebLink(run.Style.Link) is { } href)
                { attrs["link"] = href; span = new JsonObject { ["href"] = href, ["spans"] = new JsonArray(span) }; }
                spans.Add(span);
                JsonObject op = new() { ["insert"] = run.Text };
                if (attrs.Count != 0) op["attributes"] = attrs;
                ops.Add(op);
            }
            JsonObject end = new() { ["insert"] = "\n" };
            if (line.ListKind is "bullet" or "ordered") end["attributes"] = new JsonObject { ["list"] = line.ListKind };
            ops.Add(end);
            paragraphs.Add(new JsonObject { ["spans"] = spans });
        }
        notes["plain"] = new JsonObject { ["content"] = PlainText };
        notes["ops"] = new JsonObject { ["ops"] = ops };
        notes["html"] = new JsonObject { ["content"] = new JsonObject { ["paragraphs"] = paragraphs } };
    }

    internal XElement ToHtml(XNamespace contentNs)
    {
        XNamespace html = "http://www.w3.org/1999/xhtml";
        var root = new XElement(contentNs+"html", new XAttribute(XNamespace.Xmlns+"xhtml",html.NamespaceName));
        XElement? list = null;
        foreach (var line in Lines)
        {
            XName? kind = line.ListKind switch { "ordered" => html+"ol", "bullet" => html+"ul", _ => null };
            if (kind is null) list = null;
            else if (list?.Name != kind) { list = new XElement(kind); root.Add(list); }
            var p = new XElement(html+(list is null?"p":"li")); (list ?? root).Add(p);
            foreach (var run in line.Runs)
            {
                XNode fragment = new XText(run.Text);
                if (run.Style.Underline) fragment = new XElement(html+"u",fragment);
                if (run.Style.Italic) fragment = new XElement(html+"i",fragment);
                if (run.Style.Bold) fragment = new XElement(html+"b",fragment);
                if (NoteStyle.WebLink(run.Style.Link) is { } href) fragment = new XElement(html+"a",new XAttribute("href",href),fragment);
                p.Add(fragment);
            }
        }
        return root;
    }
}

public sealed partial class Topic
{
    public RichNote ReadRichNote()
    {
        var notes = Json?["notes"] as JsonObject;
        if ((notes?["ops"] as JsonObject)?["ops"] is JsonArray { Count: > 0 } ops) return RichNote.FromOps(ops);
        JsonNode? Content(string key) => (notes?[key] as JsonObject)?["content"] ?? notes?[key];
        if (Content("html") is JsonObject html && html["paragraphs"] is JsonArray { Count: > 0 } lines) return RichNote.FromSpans(lines);
        if (Child(Child(Xml,"notes"),"html") is { } element) return RichNote.FromHtml(element);
        foreach (var node in new[]{Content("html"),Content("realHTML")})
        {
            if (node is not JsonValue raw || !raw.TryGetValue<string>(out var markup)) continue;
            try
            {
                const string namespaces = "xmlns:xhtml='http://www.w3.org/1999/xhtml' xmlns:xlink='http://www.w3.org/1999/xlink'";
                using var input = new StringReader("<body "+namespaces+">"+markup+"</body>");
                using var reader = XmlReader.Create(input,new XmlReaderSettings { DtdProcessing=DtdProcessing.Prohibit, XmlResolver=null });
                return RichNote.FromHtml(XElement.Load(reader,LoadOptions.PreserveWhitespace));
            }
            catch (XmlException) { /* Fall through to the XMind plain-text representation. */ }
        }
        return RichNote.FromText(Notes);
    }

    public void SetRichNote(RichNote value)
    {
        if (value.SameAs(ReadRichNote())) return;
        if (Json is not null)
        {
            if (Json["notes"] is not JsonObject notes) Json["notes"] = notes = [];
            foreach (var key in new[]{"ops","plain","html","realHTML"}) notes.Remove(key);
            if (value.PlainText.Length != 0) value.WriteModern(notes);
            if (notes.Count == 0) Json.Remove("notes");
        }
        else
        {
            var notes = Ensure(Xml!,"notes");
            notes.Elements().Where(e=>e.Name.LocalName is "html" or "plain").Remove();
            if (value.PlainText.Length != 0)
            { notes.Add(value.ToHtml(notes.Name.Namespace)); Ensure(notes,"plain").Value = value.PlainText; }
            if (!notes.HasElements) notes.Remove();
        }
    }
}
