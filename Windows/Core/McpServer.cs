using System.Text.Json;
using System.Text.Json.Nodes;

namespace Mozhi.Core;

// This process owns its background documents. Communication is newline-delimited UTF-8 on stdio.
public sealed class McpServer
{
    const string Modern = "2026-07-28";
    static readonly string[] Handshakes = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
    static readonly object Info = new { name = "mozhi", title = "墨枝", version = MapDocument.ProductVersion };
    static readonly object Capabilities = new { tools = new { } };
    const string Instructions = "使用 create_document 或 open_document 在后台操作导图。用返回的 documentId 继续读取、编辑、保存并关闭文档。";
    sealed class Session(MapDocument doc)
    {
        public MapDocument Doc = doc;
        public string Id = Guid.NewGuid().ToString("N");
        public string Sheet = doc.Sheets[0].Id;
        public int Revision;
        public bool Dirty = doc.FilePath is null;
    }
    readonly Dictionary<string, Session> docs = [];
    Session? active;
    string? negotiated;
    static object Str(string description) => new { type = "string", description };
    static object Int(int minimum, int maximum) => new { type = "integer", minimum, maximum };
    static object Fields(Dictionary<string, object> properties, params string[] required) =>
        new { type = "object", properties, required, additionalProperties = false };

    static Dictionary<string, object> Operations(string name, (string, object)[] optional, params string[] required)
    {
        Dictionary<string, object> props = new() { ["op"] = new { type = "string", @enum = new[] { name } } };
        foreach (var (key, type) in optional) props.Add(key, type);
        return new() { ["type"] = "object", ["properties"] = props, ["required"] = required.Prepend("op").ToArray(), ["additionalProperties"] = false };
    }
    static readonly object[] Definitions = MakeDefinitions();
    static object[] MakeDefinitions()
    {
        var title = Str("主题文字");
        var id = Str("主题 ID 或同批次的 $ref");
        var refer = Str("本批次的引用名");
        var edits = new { type = "array", minItems = 1, maxItems = 200, items = new { oneOf = new[] {
            Operations("add_topic", [("title",title),("parentId",id),("ref",refer)], "title"),
            Operations("update_topic", [("topicId",id),("title",title),("notes",Str("纯文本笔记")),("link",Str("网址、文件 URI 或 xmind:#主题ID")),
                ("folded",new { type="boolean" }),("labels",new { type="array", items = new {type="string"} })], "topicId"),
            Operations("add_sheet", [("title",title),("rootTitle",title),("ref",refer)], "title"),
            Operations("rename_sheet", [("title",title)], "title"),
            Operations("add_boundary", [("topicIds",new { type="array", minItems=1, maxItems=300, items=id }),("title",title)], "topicIds"),
            Operations("add_relationship", [("fromId",id),("toId",id),("title",title)], "fromId","toId"),
            Operations("delete_topic", [("topicId",id)], "topicId")
        } } };
        var target = Str("打开或新建时返回的文档 ID");
        var sheet = Str("画布 ID，默认当前画布");
        var path = Str("本地 .xmind 文件的绝对路径");
        static object Tool(string name, string description, Dictionary<string, object> props, params string[] required) =>
            new { name = "mozhi_" + name, description, inputSchema = Fields(props, required) };
        return [
            Tool("list_documents","列出此连接的后台导图。",[]),
            Tool("create_document","在后台新建导图。",new(){["title"]=title,["sheetTitle"]=title},"title"),
            Tool("open_document","在后台打开本地文件。",new(){["path"]=path},"path"),
            Tool("read_map","读取或搜索主题、备注和标签，按 nextOffset 翻页。",new(){["documentId"]=target,["sheetId"]=sheet,["topicId"]=id,["query"]=Str("搜索词"),["depth"]=Int(0,191),["limit"]=Int(1,300),["offset"]=Int(0,120000)}),
            Tool("edit_map","一次提交整批编辑，任何一步出错会回滚。",new(){["documentId"]=target,["sheetId"]=sheet,["expectedRevision"]=Int(0,int.MaxValue),["operations"]=edits},"operations"),
            Tool("save_document","首次保存需指定路径，另存为需使用新文件名。",new(){["documentId"]=target,["path"]=path}),
            Tool("close_document","关闭已保存的后台导图。",new(){["documentId"]=target})
        ];
    }

    public void Run(TextReader input, TextWriter output)
    {
        try { ProcessRequests(input, output); }
        finally
        {
            foreach (var session in docs.Values) session.Doc.Dispose();
            docs.Clear();
            active = null;
        }
    }

    void ProcessRequests(TextReader input, TextWriter output)
    {
        while (input.ReadLine() is { } line)
        {
            if (string.IsNullOrWhiteSpace(line)) continue;
            JsonObject? message;
            try { message = JsonNode.Parse(line) as JsonObject; }
            catch (JsonException) { Respond(output, null, null, -32700, "Parse error"); continue; }
            if (message is null || message["jsonrpc"]?.ToString() != "2.0" || message["method"] is not JsonValue)
            { Respond(output, message?["id"], null, -32600, "Invalid request"); continue; }
            if (!message.TryGetPropertyValue("id", out var id)) continue;
            try
            {
                var args = message["params"] as JsonObject ?? [];
                var method = message["method"]!.ToString();
                string? protocol = (string?)args["_meta"]?["io.modelcontextprotocol/protocolVersion"];
                bool modern = method == "server/discover" || protocol == Modern;
                if (protocol is not null && protocol != Modern && protocol != negotiated)
                { Respond(output, id, null, -32022, "Unsupported protocol version"); continue; }
                object result = method switch
                {
                    "initialize" => Initialize(args),
                    "server/discover" => new { capabilities = Capabilities, instructions = Instructions, supportedVersions = new[] { Modern }.Concat(Handshakes) },
                    "ping" => new { },
                    "tools/list" when Ready(args) => new { tools = Definitions },
                    "tools/call" when Ready(args) => CallTool(args),
                    "tools/call" or "tools/list" => throw new InvalidOperationException("Initialize the MCP connection first"),
                    _ => throw new MissingMethodException("Method not found")
                };
                if (modern)
                {
                    var payload = JsonSerializer.SerializeToNode(result)!.AsObject();
                    payload["resultType"] = "complete";
                    payload["_meta"] = new JsonObject { ["io.modelcontextprotocol/serverInfo"] = JsonSerializer.SerializeToNode(Info) };
                    if (method is "server/discover" or "tools/list") { payload["ttlMs"] = 3_600_000; payload["cacheScope"] = "public"; }
                    result = payload;
                }
                Respond(output, id, result);
            }
            catch (Exception e) { Respond(output, id, null, e is MissingMethodException ? -32601 : -32602, e.Message); }
        }
    }

    bool Ready(JsonObject args) => negotiated is not null || args["_meta"]?["io.modelcontextprotocol/protocolVersion"]?.ToString() == Modern;
    object Initialize(JsonObject args)
    {
        string? version = args["protocolVersion"]?.ToString();
        negotiated = Handshakes.Contains(version) || version == Modern ? version : Handshakes[0];
        return new { protocolVersion = negotiated, serverInfo = Info, capabilities = Capabilities, instructions = Instructions };
    }
    static void Respond(TextWriter output, JsonNode? id, object? result, int code = 0, string message = "")
    {
        object envelope = code == 0 ? new { jsonrpc = "2.0", id, result } : new { jsonrpc = "2.0", id, error = new { code, message } };
        output.WriteLine(JsonSerializer.Serialize(envelope));
        output.Flush();
    }
    static string Required(JsonObject obj, string key) => obj[key]?.GetValue<string>() is { Length: > 0 } value ? value : throw new ArgumentException("缺少 " + key);
    static string FileName(string value) => Path.IsPathFullyQualified(value) && Path.GetExtension(value).Equals(".xmind", StringComparison.OrdinalIgnoreCase)
        ? Path.GetFullPath(value) : throw new InvalidDataException("请提供本地 .xmind 文件的绝对路径。");

    object CallTool(JsonObject parameters)
    {
        var name = Required(parameters, "name");
        var args = parameters["arguments"] as JsonObject ?? [];
        try
        {
            object result = Invoke(name, args);
            return new { structuredContent = result, content = new[] { new { type = "text", text = JsonSerializer.Serialize(result) } } };
        }
        catch (Exception error)
        {
            return new { isError = true, content = new[] { new { type = "text", text = error.Message } } };
        }
    }

    object Describe(Session s) => new { documentId = s.Id, title = s.Doc.FilePath is null ? "未命名" : Path.GetFileNameWithoutExtension(s.Doc.FilePath),
        path = s.Doc.FilePath, dirty = s.Dirty, revision = s.Revision, windowVisible = false, active = s == active, activeSheetId = s.Sheet,
        sheets = s.Doc.Sheets.Select(sh => new { sheetId = sh.Id, title = sh.Title, rootTopicId = sh.Root.Id }).ToArray() };

    object Invoke(string name, JsonObject args)
    {
        if (name == "mozhi_list_documents") return new { documents = docs.Values.Select(Describe).ToArray() };
        if (args["show"]?.GetValue<bool>() == true) throw new ArgumentException("Windows MCP 在后台处理文件。");
        if (name is "mozhi_create_document" or "mozhi_open_document")
        {
            var path = name == "mozhi_open_document" ? FileName(Required(args, "path")) : null;
            if (path is not null && docs.Values.FirstOrDefault(s => string.Equals(path, s.Doc.FilePath, OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal)) is { } found)
                return Describe(active = found);
            if (docs.Count >= 32) throw new InvalidOperationException("请先关闭已保存的后台文档。");
            var doc = path is null ? MapDocument.Create(Required(args, "title"), (string?)args["sheetTitle"] ?? "画布 1") : MapDocument.Open(path);
            active = new(doc);
            docs.Add(active.Id, active);
            return Describe(active);
        }
        var s = args["documentId"] is null ? active : docs.GetValueOrDefault(args["documentId"]!.ToString());
        if (s is null) throw new InvalidOperationException("请先指定已经打开的文档。");
        var sheet = s.Doc.GetSheet((string?)args["sheetId"] ?? s.Sheet);
        switch (name)
        {
            case "mozhi_read_map": return Read(s, sheet, args);
            case "mozhi_edit_map": return Edit(s, sheet, args);
            case "mozhi_save_document":
                var path = FileName((string?)args["path"] ?? s.Doc.FilePath ?? throw new ArgumentException("首次保存需要路径。"));
                s.Doc.Save(path, false);
                s.Dirty = false;
                return Describe(s);
            case "mozhi_close_document":
                if (s.Dirty) throw new InvalidOperationException("请先保存文档。");
                docs.Remove(s.Id);
                s.Doc.Dispose();
                if (active == s) active = docs.Values.LastOrDefault();
                return new { documentId = s.Id, closed = true };
            default: throw new ArgumentException("未知工具。");
        }
    }

    static object Read(Session s, Sheet sheet, JsonObject args)
    {
        var root = args["topicId"] is null ? sheet.Root : sheet.Find(Required(args, "topicId")).Topic;
        string query = (string?)args["query"] ?? "";
        int depth = Math.Clamp((int?)args["depth"] ?? (query.Length != 0 ? 191 : 3), 0, 191);
        int offset = Math.Max(0, (int?)args["offset"] ?? 0), limit = Math.Clamp((int?)args["limit"] ?? 100, 1, 300);
        var rows = sheet.Walk(root, depth).Where(r => query.Length == 0 || new[] { r.Topic.Title, r.Topic.Notes }.Concat(r.Topic.Labels)
            .Any(text => text.Contains(query, StringComparison.OrdinalIgnoreCase))).ToList();
        var topics = rows.Skip(offset).Take(limit).Select(r => new { id = r.Topic.Id, topicId = r.Topic.Id, parentId = r.Parent?.Id, title = r.Topic.Title, group = r.Group,
            depth = r.Depth, notes = r.Topic.Notes,
            image = r.Topic.Image is { } img ? new { path=img.Path, width=img.Width, height=img.Height } : null,
            boundaries = r.Topic.Boundaries.Take(30).Select(b=>new { id=b.Id, title=b.Title, range=b.Attribute("range") }).ToArray(), labels = r.Topic.Labels, link = r.Topic.Link, folded = r.Topic.Folded, childCount = r.Topic.AllChildren().Count() }).ToList();
        var pageIds=topics.Select(t=>t.id).ToHashSet();
        var related=sheet.Relationships.Where(r=>pageIds.Contains(r.From)||pageIds.Contains(r.To)).ToList();
        return new { documentId = s.Id, sheetId = sheet.Id, sheetTitle = sheet.Title, rootTopicId = sheet.Root.Id, revision = s.Revision,
            total = rows.Count, nextOffset = (int?)(offset + topics.Count < rows.Count ? offset + topics.Count : null), topics,
            relationshipCount=related.Count, relationships=related.Take(300).Select(r=>new { id=r.Id, title=r.Title, fromId=r.From, toId=r.To }).ToArray() };
    }

    static object Edit(Session s, Sheet sheet, JsonObject args)
    {
        if (args["expectedRevision"] is not null && (int?)args["expectedRevision"] != s.Revision) throw new InvalidOperationException("文档已更改，请重新读取。");
        if (args["operations"] is not JsonArray ops || ops.Count is < 1 or > 200) throw new ArgumentException("每批需要 1 至 200 个操作。");
        byte[] before = s.Doc.Snapshot();
        Dictionary<string,string> refs = [];
        List<object> results = [];
        TopicRow Find(string id) => sheet.Find(id.StartsWith('$') ? refs[id[1..]] : id);
        try
        {
            foreach (var node in ops)
            {
                var op = node as JsonObject ?? throw new ArgumentException("操作格式无效。");
                var kind = Required(op, "op");
                string? topicId = null, boundaryId = null, relationshipId = null;
                switch (kind)
                {
                    case "add_sheet":
                        sheet = s.Doc.AddSheet(Required(op, "title"), (string?)op["rootTitle"] ?? "中心主题");
                        topicId = sheet.Root.Id;
                        break;
                    case "rename_sheet": sheet.Title = Required(op, "title"); break;
                    case "add_topic":
                        var parent = op["parentId"] is null ? sheet.Root : Find(Required(op, "parentId")).Topic;
                        parent.Folded = false;
                        topicId = parent.Insert(Required(op, "title")).Id;
                        break;
                    case "add_boundary":
                        if (op["topicIds"] is not JsonArray { Count: >=1 and <=300 } ids) throw new ArgumentException("请选择外框中的主题。");
                        boundaryId=sheet.AddBoundary(ids.Select(x=>Find(x!.GetValue<string>()).Topic.Id),(string?)op["title"]??"").Id;
                        break;
                    case "add_relationship":
                        var relationship=sheet.Connect(Find(Required(op,"fromId")).Topic.Id,Find(Required(op,"toId")).Topic.Id);
                        if (op["title"] is JsonValue title) relationship.Title=title.GetValue<string>();
                        relationshipId=relationship.Id;
                        break;
                    case "delete_topic":
                        var row = Find(Required(op,"topicId"));
                        topicId = row.Topic.Id;
                        s.Doc.DeleteTopic(sheet, row);
                        break;
                    case "update_topic":
                        var item = Find(Required(op, "topicId")).Topic;
                        topicId = item.Id;
                        if (op["title"] is not null) item.Title = op["title"]!.GetValue<string>();
                        if (op["notes"] is not null) item.Notes = op["notes"]!.GetValue<string>();
                        if (op["folded"] is not null) item.Folded = op["folded"]!.GetValue<bool>();
                        if (op["labels"] is not null) item.Labels = op["labels"]!.AsArray().Select(x => x!.GetValue<string>()).ToArray();
                        if (op["link"] is not null)
                        {
                            var link = op["link"]!.GetValue<string>();
                            if (!Topic.SupportedLink(link)) throw new ArgumentException("链接地址无效。");
                            item.ReplaceLink(link);
                        }
                        break;
                    default: throw new ArgumentException("未知操作 " + kind);
                }
                if (op["ref"] is not null && topicId is not null) refs.Add(Required(op,"ref"), topicId);
                results.Add(new { op = kind, sheetId = sheet.Id, topicId, boundaryId, relationshipId });
            }
            s.Doc.Validate();
        }
        catch { s.Doc.Restore(before); throw; }
        bool changed = !before.AsSpan().SequenceEqual(s.Doc.Snapshot());
        if (changed) { s.Revision++; s.Dirty = true; }
        s.Sheet = sheet.Id;
        return new { documentId = s.Id, sheetId = sheet.Id, revision = s.Revision, changed, results, refs };
    }
}
