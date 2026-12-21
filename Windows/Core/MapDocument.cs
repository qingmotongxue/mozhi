using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Xml;
using System.Xml.Linq;

namespace Mozhi.Core;

public sealed partial class MapDocument : IDisposable
{
    internal static string ProductVersion => typeof(MapDocument).Assembly.GetName().Version!.ToString(3);
    const int ContentLimit = 48 * 1024 * 1024;
    const long ArchiveLimit = 1024L * 1024 * 1024;
    static readonly JsonDocumentOptions ReadOptions = new() { MaxDepth = 768 };
    static readonly JsonSerializerOptions WriteOptions = new() { MaxDepth = 768 };
    JsonArray? json;
    XDocument? xml;
    ZipArchive? resources;
    byte[]? originalDigest;
    public string? FilePath { get; private set; }
    public bool Legacy => xml is not null;
    string ContentName => Legacy ? "content.xml" : "content.json";
    public List<Sheet> Sheets => json is not null ? json.OfType<JsonObject>().Select(x => new Sheet(x)).ToList()
        : xml!.Root!.Elements().Where(x => x.Name.LocalName == "sheet").Select(x => new Sheet(x)).ToList();

    public static MapDocument Create(string title = "中心主题", string sheetName = "画布 1")
    {
        var document = new MapDocument { json = [] };
        document.AddSheet(sheetName, title);
        return document;
    }

    public Sheet AddSheet(string title, string rootTitle = "中心主题")
    {
        if (json is not null)
        {
            var item = MapItem.Record("sheet", title);
            item["rootTopic"] = MapItem.Record("topic", rootTitle);
            item["rootTopic"]!["structureClass"] = "org.xmind.ui.map.unbalanced";
            json.Add(item);
            return new Sheet(item);
        }
        var root = xml!.Root!;
        var sheet = MapItem.Record(root.Name.Namespace, "sheet", title);
        sheet.Add(MapItem.Record(root.Name.Namespace, "topic", rootTitle));
        root.Add(sheet);
        return new Sheet(sheet);
    }

    public static MapDocument Open(string path)
    {
        path = Path.GetFullPath(path);
        using var input = File.OpenRead(path);
        var archive = CaptureArchive(input, out var digest);
        try
        {
            var doc = new MapDocument { FilePath = path, originalDigest = digest, resources = archive };
            doc.LoadArchive(archive);
            return doc;
        }
        catch
        {
            archive.Dispose();
            throw;
        }
    }

    // A workbook can outlive its path. Keep the compressed resource data independent of
    // the original file, and spill large archives to a private, short-lived file.
    static ZipArchive CaptureArchive(Stream input, out byte[] digest)
    {
        input.Position = 0;
        Stream copy = input.Length <= 2 * 1024 * 1024
            ? new MemoryStream((int)input.Length)
            : new FileStream(Path.Combine(Path.GetTempPath(), Path.GetRandomFileName()),
                FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None, 4096, FileOptions.DeleteOnClose);
        try
        {
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            var buffer = new byte[64 * 1024];
            int count;
            while ((count = input.Read(buffer)) > 0)
            {
                copy.Write(buffer, 0, count);
                hash.AppendData(buffer, 0, count);
            }
            digest = hash.GetHashAndReset();
            copy.Position = 0;
            return new ZipArchive(copy, ZipArchiveMode.Read);
        }
        catch
        {
            copy.Dispose();
            throw;
        }
    }

    public void Dispose() => resources?.Dispose();

    void LoadArchive(ZipArchive archive)
    {
        long total = 0;
        var names = new HashSet<string>(StringComparer.Ordinal);
        foreach (var entry in archive.Entries)
        {
            if (!names.Add(entry.FullName) || names.Count > 32000 || entry.Length > ArchiveLimit - total)
                throw new InvalidDataException("导图包超过大小限制或存在重复文件。");
            total += entry.Length;
        }
        var content = archive.GetEntry("content.json") ?? archive.GetEntry("content.xml")
            ?? throw new InvalidDataException("文件中没有可读取的 XMind 导图。");
        if (content.Length > ContentLimit) throw new InvalidDataException("导图内容过大。");
        using var data = content.Open();
        LoadContent(data, content.FullName == "content.xml");
        archivedImageRefs = ImageReferences();
    }

    void LoadContent(Stream data, bool legacy)
    {
        if (legacy)
        {
            using var reader = XmlReader.Create(data, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = ContentLimit });
            var parsed = XDocument.Load(reader, LoadOptions.PreserveWhitespace);
            if (parsed.Root?.Name.LocalName != "xmap-content") throw new InvalidDataException("无法识别 XMind 8 文档。");
            xml = parsed;
            json = null;
        }
        else
        {
            json = JsonNode.Parse(data, documentOptions: ReadOptions) as JsonArray
                ?? throw new InvalidDataException("无法读取此导图，请确认文件未加密。");
            xml = null;
        }
        Validate();
    }

    public void Validate()
    {
        var sheets = Sheets;
        if (sheets.Count == 0 || (json is not null && json.Count != sheets.Count)) throw new InvalidDataException("导图缺少有效画布。");
        var ids = new HashSet<string>(StringComparer.Ordinal);
        foreach (var sheet in sheets)
        {
            if (sheet.Id.Length == 0 || !ids.Add(sheet.Id)) throw new InvalidDataException("画布 ID 缺失或重复。");
            foreach (var row in sheet.Walk(maxDepth: 193))
                if (row.Depth >= 192 || ids.Count >= 120_100 || row.Topic.Id.Length == 0 || !ids.Add(row.Topic.Id))
                    throw new InvalidDataException("主题层级过深、数量过多或 ID 无效。");
        }
    }

    public Sheet GetSheet(string id) => Sheets.FirstOrDefault(s => s.Id == id) ?? throw new InvalidDataException("找不到指定画布。");

    public void DeleteTopic(Sheet sheet, TopicRow row)
    {
        if (row.Parent is null) throw new InvalidOperationException("中心主题不能删除。");
        var removed = sheet.Walk(row.Topic).Select(r => r.Topic.Id).ToHashSet();
        if (row.Group == "attached")
            row.Parent.UpdateRanges(row.Parent.Children().FindIndex(t => t.Id == row.Topic.Id), true);
        row.Topic.Detach();
        if (row.Group == "summary")
        {
            if (row.Parent.Json?["summaries"] is JsonArray records)
                foreach (var item in records.OfType<JsonObject>().Where(x=>removed.Contains((string?)x["topicId"] ?? "")).ToArray())
                    records.Remove(item);
            if (row.Parent.Xml is not null)
                MapItem.Child(row.Parent.Xml,"summaries")?.Elements().Where(x=>removed.Contains((string?)x.Attribute("topic-id") ?? "")).Remove();
        }
        if (sheet.Json?["relationships"] is JsonArray relations)
            foreach (var rel in relations.OfType<JsonObject>().Where(r => removed.Contains(r["end1Id"]?.ToString() ?? "") || removed.Contains(r["end2Id"]?.ToString() ?? "")).ToArray())
                relations.Remove(rel);
        if (sheet.Xml is not null)
            MapItem.Child(sheet.Xml, "relationships")?.Elements().Where(r => removed.Contains((string?)r.Attribute("end1") ?? "") || removed.Contains((string?)r.Attribute("end2") ?? "")).Remove();
    }

    public byte[] Snapshot()
    {
        using var output = new MemoryStream();
        if (json is not null) JsonSerializer.Serialize(output, json, WriteOptions);
        else xml!.Save(output, SaveOptions.DisableFormatting);
        return output.ToArray();
    }

    public void Restore(byte[] snapshot)
    {
        using var stream = new MemoryStream(snapshot, false);
        LoadContent(stream, Legacy);
    }

    public byte[]? ReadAsset(string path, long limit)
    {
        if (pendingAssets.TryGetValue(path,out var pending)) return pending.Data.Length <= limit ? pending.Data.ToArray() : null;
        if (!(path.StartsWith("attachments/") || path.StartsWith("resources/"))) return null;
        var entry = resources?.GetEntry(path);
        if (entry is null || entry.Length > limit) return null;
        using var source = entry.Open();
        using var output = new MemoryStream(checked((int)entry.Length));
        source.CopyTo(output);
        return output.ToArray();
    }

    static FileStream? OpenExisting(string path)
    {
        try { return new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete); }
        catch (FileNotFoundException) { return null; }
    }

    public void Save(string path, bool replaceExisting = true)
    {
        path = Path.GetFullPath(path);
        if (!string.Equals(Path.GetExtension(path), ".xmind", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("文件名需要以 .xmind 结尾。");
        var sameFile = string.Equals(path, FilePath, OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal);
        if (!sameFile && !replaceExisting && File.Exists(path)) throw new IOException("另存为的目标文件已存在。");
        Validate();
        var content = Snapshot();
        if (content.Length > ContentLimit) throw new InvalidDataException("导图内容过大。");
        string temporary = Path.Combine(Path.GetDirectoryName(path)!, "." + Guid.NewGuid().ToString("N") + ".tmp");
        ZipArchive? nextArchive = null;
        try
        {
            // Serialize cooperating saves to this destination, including saves from a separate MCP process.
            string lockPath = Path.Combine(Path.GetDirectoryName(path)!, "." + Path.GetFileName(path) + ".mozhi-lock");
            using var saveLock = new FileStream(lockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None, 1, FileOptions.DeleteOnClose);
            byte[] digest;
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None))
            {
                using (var output = new ZipArchive(file, ZipArchiveMode.Create, true))
                {
                    WriteResources(output, resources);
                    if (resources is null)
                    {
                        var metadata = new JsonObject { ["creator"] = new JsonObject { ["name"] = "墨枝", ["version"] = ProductVersion },
                            ["activeSheetId"] = Sheets[0].Id, ["dataStructureVersion"] = "2" };
                        Write(output, "metadata.json", Encoding.UTF8.GetBytes(metadata.ToJsonString()));
                    }
                    Write(output, ContentName, content);
                }
                file.Flush(true);
                nextArchive = CaptureArchive(file, out digest);
            }
            // Only a write back to the current path depends on its on-disk version. If
            // it vanished, recreate it without clobbering a file that appears meanwhile.
            using var current = sameFile ? OpenExisting(path) : null;
            if (current is not null && !SHA256.HashData(current).AsSpan().SequenceEqual(originalDigest))
                throw new IOException("原文件已被其他程序修改，请将当前导图另存为新文件。");
            File.Move(temporary, path, sameFile ? current is not null : replaceExisting);
            var previous = resources;
            resources = nextArchive;
            nextArchive = null;
            FilePath = path;
            originalDigest = digest;
            previous?.Dispose();
            archivedImageRefs = ImageReferences();
            foreach (var key in pendingAssets.Keys.Where(archivedImageRefs.Contains).ToArray()) pendingAssets.Remove(key);
        }
        finally
        {
            nextArchive?.Dispose();
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    static void Write(ZipArchive archive, string name, byte[] data)
    {
        using var output = archive.CreateEntry(name).Open();
        output.Write(data);
    }
}
