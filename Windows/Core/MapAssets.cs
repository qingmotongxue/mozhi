using System.Drawing;
using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.Json.Nodes;
using System.Xml;
using System.Xml.Linq;

namespace Mozhi.Core;

public sealed partial class Topic
{
    static readonly XNamespace Xhtml = "http://www.w3.org/1999/xhtml", Svg = "http://www.w3.org/2000/svg";

    internal void SetImage(string path, SizeF size)
    {
        if (!(size.Width >= 1 && size.Height >= 1 && size.Width <= 100_000 && size.Height <= 100_000))
            throw new InvalidDataException("图片尺寸超出范围。");
        if (Json is not null)
        {
            if (Json["image"] is not JsonObject image) Json["image"] = image = new();
            image["src"] = "xap:" + path;
            image["width"] = size.Width; image["height"] = size.Height;
        }
        else
        {
            var image = Child(Xml,"img");
            if (image is null) { Xml!.Add(image = new XElement(Xhtml+"img")); }
            var root = Xml!.Document!.Root!;
            if (root.GetPrefixOfNamespace(Xhtml) is null) root.SetAttributeValue(XNamespace.Xmlns+"xhtml",Xhtml.NamespaceName);
            if (root.GetPrefixOfNamespace(Svg) is null) root.SetAttributeValue(XNamespace.Xmlns+"svg",Svg.NamespaceName);
            void Set(XName name,string val)
            {
                var original = image.Attributes().FirstOrDefault(a=>a.Name.LocalName==name.LocalName);
                image.SetAttributeValue(original?.Name ?? name,val);
            }
            Set(Xhtml+"src","xap:" + path);
            Set(Svg+"width",size.Width.ToString("R",CultureInfo.InvariantCulture));
            Set(Svg+"height",size.Height.ToString("R",CultureInfo.InvariantCulture));
        }
    }

    public void ResizeImage(SizeF size)
    {
        if (Image is not { } image) throw new InvalidOperationException("此主题没有图片。");
        SetImage(image.Path,size);
    }

    public void RemoveImage()
    {
        if (Json is not null) Json.Remove("image");
        else Child(Xml,"img")?.Remove();
    }
}

public sealed partial class MapDocument
{
    public const int ImageLimit = 24 * 1024 * 1024;
    sealed record Asset(byte[] Data,string Mime);
    readonly Dictionary<string,Asset> pendingAssets = new(StringComparer.Ordinal);
    HashSet<string> archivedImageRefs = new(StringComparer.Ordinal);
    HashSet<string> historyAssets = new(StringComparer.Ordinal);
    static bool OwnedImage(string path) => path.StartsWith("resources/mozhi-",StringComparison.Ordinal);

    public string ImportImage(Topic topic,byte[] data,string mime,int width,int height)
    {
        string ext = mime switch { "image/png"=>"png", "image/jpeg"=>"jpg", "image/gif"=>"gif", _=>throw new InvalidDataException("图片格式不支持。") };
        if (data.Length is 0 or > ImageLimit || width<=0 || height<=0) throw new InvalidDataException("图片无效或超过 24 MB。");
        float scale = Math.Min(1, Math.Min(256f/width,176f/height));
        string path = "resources/mozhi-" + Guid.NewGuid().ToString("N") + "." + ext;
        topic.SetImage(path,new(Math.Max(1,MathF.Floor(width*scale)),Math.Max(1,MathF.Floor(height*scale))));
        pendingAssets.Add(path,new(data.ToArray(),mime));
        return path;
    }

    public HashSet<string> ImageReferences()
    {
        var paths = new HashSet<string>(StringComparer.Ordinal);
        void Add(string? value) { if (Topic.EmbeddedPath(value) is { } path && OwnedImage(path)) paths.Add(path); }
        void Scan(JsonNode? node)
        {
            if (node is JsonObject obj) { foreach (var pair in obj) Scan(pair.Value); }
            else if (node is JsonArray list) { foreach (var item in list) Scan(item); }
            else if (node is JsonValue v && v.TryGetValue<string>(out var text)) Add(text);
        }
        if (json is not null) Scan(json);
        else foreach (var attr in xml!.Descendants().Attributes()) Add(attr.Value);
        return paths;
    }

    public void RetainHistoryAssets(IEnumerable<string> paths)
    {
        historyAssets = paths.ToHashSet(StringComparer.Ordinal);
        var keep = ImageReferences();
        foreach (var key in pendingAssets.Keys.Where(p=>!keep.Contains(p) && !historyAssets.Contains(p)).ToArray()) pendingAssets.Remove(key);
    }

    static byte[] EntryBytes(ZipArchiveEntry entry, int limit)
    {
        if (entry.Length > limit) throw new InvalidDataException("文件资源过大。");
        using var input = entry.Open();
        using var result = new MemoryStream((int)entry.Length);
        input.CopyTo(result); return result.ToArray();
    }

    void WriteResources(ZipArchive output,ZipArchive? original)
    {
        var needed = ImageReferences();
        var added = pendingAssets.Where(p=>needed.Contains(p.Key) && original?.GetEntry(p.Key) is null).ToDictionary();
        var removed = original?.Entries.Where(e=>archivedImageRefs.Contains(e.FullName) && !needed.Contains(e.FullName)).Select(e=>e.FullName).ToHashSet() ?? [];
        string manifestPath = Legacy ? "META-INF/manifest.xml" : "manifest.json";
        bool updateManifest = original is null || added.Count != 0 || removed.Count != 0;
        if (original is not null)
        {
            output.Comment = original.Comment;
            foreach (var entry in original.Entries)
            {
                string name = entry.FullName;
                if (name == ContentName || updateManifest && name == manifestPath) continue;
                if (removed.Contains(name))
                {
                    if (historyAssets.Contains(name) && !pendingAssets.ContainsKey(name))
                    {
                        var mime = Path.GetExtension(name).ToLowerInvariant() switch { ".gif"=>"image/gif", ".jpg" or ".jpeg"=>"image/jpeg", _=>"image/png" };
                        pendingAssets[name] = new(EntryBytes(entry,ImageLimit),mime);
                    }
                    continue;
                }
                var copy = output.CreateEntry(name);
                copy.Comment=entry.Comment; copy.LastWriteTime=entry.LastWriteTime; copy.ExternalAttributes=entry.ExternalAttributes;
                using var from=entry.Open(); using var to=copy.Open(); from.CopyTo(to);
            }
        }
        foreach (var pair in added) Write(output,pair.Key,pair.Value.Data);
        if (!updateManifest) return;
        var entryData = original?.GetEntry(manifestPath) is { } existing ? EntryBytes(existing,8*1024*1024) : null;
        if (!Legacy)
        {
            var manifest = entryData is null ? new JsonObject() : JsonNode.Parse(entryData) as JsonObject ?? throw new InvalidDataException("无效的资源清单。");
            if (manifest["file-entries"] is not JsonObject entries) manifest["file-entries"]=entries=new();
            entries.TryAdd("content.json",new JsonObject());
            if (original is null || original.GetEntry("metadata.json") is not null) entries.TryAdd("metadata.json",new JsonObject());
            foreach (var path in removed) entries.Remove(path);
            foreach (var pair in added) entries[pair.Key]=new JsonObject { ["media-type"]=pair.Value.Mime };
            Write(output,manifestPath,Encoding.UTF8.GetBytes(manifest.ToJsonString()));
        }
        else
        {
            XNamespace ns = "urn:xmind:xmap:xmlns:manifest:1.0";
            XDocument manifest;
            if (entryData is null)
                manifest = new(new XElement(ns+"manifest",new XElement(ns+"file-entry",new XAttribute("full-path","content.xml"),new XAttribute("media-type","text/xml"))));
            else
            {
                using var data=new MemoryStream(entryData,false);
                using var reader=XmlReader.Create(data,new XmlReaderSettings { DtdProcessing=DtdProcessing.Prohibit, XmlResolver=null });
                manifest=XDocument.Load(reader,LoadOptions.PreserveWhitespace);
            }
            var root=manifest.Root!;
            var files=root.Elements().Where(e=>e.Name.LocalName=="file-entry").ToArray();
            foreach (var file in files)
                if (removed.Contains((string?)file.Attribute("full-path") ?? "")) file.Remove();
            foreach (var pair in added)
            {
                var file=files.FirstOrDefault(e=>(string?)e.Attribute("full-path")==pair.Key);
                if (file is null) root.Add(file=new XElement(root.Name.Namespace+"file-entry",new XAttribute("full-path",pair.Key)));
                file.SetAttributeValue("media-type",pair.Value.Mime);
            }
            using var dataOut=output.CreateEntry(manifestPath).Open(); manifest.Save(dataOut,SaveOptions.DisableFormatting);
        }
    }
}

public static class ImageSizing
{
    public static (SizeF Size,float Scale) Drag(SizeF start,SizeF textBox,SizeF available,float scale,PointF delta,int xSign,int ySign)
    {
        float aspect=start.Height/start.Width;
        float absolute=100_000/Math.Max(1,aspect);
        float minimum=Math.Min(textBox.Width,absolute);
        const float inset=22;
        float caption=textBox.Height+6;
        float fit=Math.Min(available.Width/(minimum+inset),available.Height/(minimum*aspect+caption));
        float drawScale=Math.Min(scale,Math.Max(.00001f,fit));
        float maximum=Math.Max(minimum,Math.Min(absolute,Math.Min(available.Width/drawScale-inset,(available.Height/drawScale-caption)/aspect)));
        float projected=(delta.X*xSign+delta.Y*ySign*aspect)/(scale*(1+aspect*aspect));
        float w=Math.Clamp(start.Width+projected,minimum,maximum);
        return (new(w,Math.Max(1,w*aspect)),drawScale);
    }
}
