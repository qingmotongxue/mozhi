using System.IO.Compression;
using System.Text.Json;
using System.Text.Json.Nodes;
using Mozhi.Core;

if (args is ["--mcp"])
{
    new McpServer().Run(Console.In, Console.Out);
    return;
}
if (args is ["--mac-return",var roundtrip]) { ParityChecks.CheckMacReturn(roundtrip); return; }
if (args.Length != 2) throw new ArgumentException("Usage: WindowsVerification <fixtures> <output>");
var fixtures = Path.GetFullPath(args[0]);
var output = Directory.CreateDirectory(Path.GetFullPath(args[1])).FullName;
static void Check(bool valid,string message) { if (!valid) throw new InvalidOperationException(message); }

var markdownSource = Path.Combine(fixtures,"markdown-outline.xmind");
var markdownDoc = MapDocument.Open(markdownSource);
var originalMarkdownSource = File.ReadAllBytes(markdownSource);
var markdownTarget = Path.Combine(output,"多画布.v2.md");
File.WriteAllText(markdownTarget,"旧内容");
markdownDoc.ExportMarkdown(markdownTarget);
Check(File.ReadAllBytes(markdownTarget).SequenceEqual(File.ReadAllBytes(Path.Combine(fixtures,"markdown-expected.md"))),
    "Markdown export preserves sheets, nested folded topics, notes, labels, links and UTF-8");
markdownDoc.Sheets[0].Root.Title = "尚未保存的修改";
markdownDoc.ExportMarkdown(markdownTarget);
Check(File.ReadAllText(markdownTarget).Contains("尚未保存的修改"),"export includes current edits");
try { markdownDoc.ExportMarkdown(markdownSource); throw new Exception("export replaced the XMind document"); } catch(InvalidDataException) { }
Check(markdownDoc.FilePath == markdownSource && originalMarkdownSource.SequenceEqual(File.ReadAllBytes(markdownSource)), "export keeps the source path and bytes");
var draft = MapDocument.Create();
draft.ExportMarkdown(Path.Combine(output,"草稿.md"));
Check(draft.FilePath is null,"export leaves a draft untitled");
Console.WriteLine("PASS Markdown outlines, original and draft preservation");

foreach (var type in new[] { "modern","legacy" })
{
    string path = Path.Combine(fixtures,type+"-original.xmind"), saved = Path.Combine(output,"windows-"+type+".xmind");
    var doc = MapDocument.Open(path);
    doc.ExportMarkdown(Path.Combine(output,type + ".md"));
    var sheet = doc.Sheets[0];
    var row = sheet.Find(type == "modern" ? "left" : "legacy-child");
    Check(row.Topic.HasRichNotes,"rich fixture");
    var initialNotes = row.Topic.Notes;
    var root = sheet.Root;
    if (type == "legacy") Check(root.Layout == "org.xmind.ui.logic.right", "legacy layout attribute");
    var inserted = root.Insert("Windows 子主题");
    inserted.Labels = ["发布","跨平台","发布"]; inserted.Notes = "第一行\n第二行";
    inserted.Link = "xmind:#" + row.Topic.Id; inserted.Folded = true;
    inserted.Insert("折叠的内容");
    row.Topic.Title += " · 编辑";
    var attachment = sheet.Find(type == "modern" ? "right" : "legacy-child").Topic;
    var originalLink = attachment.Link;
    attachment.ReplaceLink("https://example.org/");
    Check(attachment.Children().Any(c => c.Link == originalLink),"preserve embedded file when adding link");
    doc.AddSheet("复盘","下一步");
    doc.Save(saved);
    var read = MapDocument.Open(saved);
    Check(read.Legacy == (type=="legacy") && read.Sheets.Last().Title == "复盘","preserve format/sheets");
    Check(read.Sheets[0].Find(row.Topic.Id).Topic.HasRichNotes && read.Sheets[0].Find(row.Topic.Id).Topic.Notes == initialNotes,"retain rich notes");
    var child=read.Sheets[0].Find(inserted.Id).Topic;
    Check(child.Labels.SequenceEqual(new[]{"发布","跨平台"}) && child.Notes=="第一行\n第二行" && child.Link==inserted.Link && child.Folded,"notes/tags/links/folds");
    using var original=ZipFile.OpenRead(path); using var target=ZipFile.OpenRead(saved);
    string content=doc.Legacy?"content.xml":"content.json";
    foreach (var e in original.Entries.Where(e=>e.FullName!=content))
    {
        var other = target.GetEntry(e.FullName);
        Check(other is not null,"missing ZIP member "+e.FullName);
        using var a=e.Open(); using var b=other!.Open();
        Check(System.Security.Cryptography.SHA256.HashData(a).SequenceEqual(System.Security.Cryptography.SHA256.HashData(b)),"changed resource "+e.FullName);
    }
    Console.WriteLine($"PASS {type}: reopen, rich-note preservation, attachment, labels, link, extra sheet and untouched ZIP members");
}
ParityChecks.Run(fixtures,output);
var large=MapDocument.Open(Path.Combine(fixtures,"large-3021.xmind"));
Check(large.Sheets[0].Walk().Count()==3021,"large map");
Console.WriteLine("PASS 3,021 topics");

var fresh=MapDocument.Create("中心","第一页");
var file=Path.Combine(output,"windows-new.xmind");
fresh.Save(file);
var first=MapDocument.Open(file); var second=MapDocument.Open(file);
first.Sheets[0].Root.Insert("先保存"); first.Save(file);
try { second.Save(file); throw new Exception("stale writer overwrote file"); } catch(IOException) { }
Check(MapDocument.Open(file).Sheets[0].Root.Children().Count==1,"stale writer protection");
Console.WriteLine("PASS stale writer protection");

var inputs=new List<string>();
void Request(int id,string method,object p) => inputs.Add(JsonSerializer.Serialize(new { jsonrpc="2.0", id, method, @params=p }));
void Tool(int id,string name,object a) => Request(id,"tools/call",new { name="mozhi_"+name, arguments=a });
Request(1,"initialize",new { protocolVersion="2025-11-25" });
Tool(2,"open_document",new { path=Path.Combine(fixtures,"modern-original.xmind") });
Tool(3,"edit_map",new {operations=new object[]{new {op="add_topic",title="临时主题"},new {op="delete_topic",topicId="root-a"}}});
Tool(4,"read_map",new { query="临时主题" });
Tool(5,"edit_map",new {expectedRevision=0,operations=new object[]{new {op="add_topic",title="MCP 编辑",@ref="new"},new {op="update_topic",topicId="$new",notes="备注",labels=new[]{"标签"},link="xmind:#right"},new { op="add_boundary",topicIds=new[]{"$new"},title="MCP 外框" },new { op="add_relationship",fromId="$new",toId="right",title="MCP 关联" }}});
Tool(6,"read_map",new { query="标签", limit=1 });
Tool(7,"save_document",new { path=Path.Combine(output,"windows-mcp-saved.xmind") });
Tool(8,"close_document",new{});
using var sink=new StringWriter(); new McpServer().Run(new StringReader(string.Join("\n",inputs)),sink);
var replies=sink.ToString().Split('\n',StringSplitOptions.RemoveEmptyEntries).Select(line=>JsonNode.Parse(line)!["result"]!).ToArray();
Check(replies[2]["isError"]!.GetValue<bool>() && replies[3]["structuredContent"]!["total"]!.GetValue<int>()==0,"MCP batch rollback");
Check(replies[4]["structuredContent"]!["revision"]!.GetValue<int>()==1 && replies[5]["structuredContent"]!["total"]!.GetValue<int>()>=1,"MCP edit/read");
Check(replies[4]["structuredContent"]!["results"]![2]!["boundaryId"] is not null && replies[5]["structuredContent"]!["relationships"]!.AsArray().Any(r=>r?["title"]?.ToString()=="MCP 关联"),"MCP boundary and relationship edits");
Check(replies[6]["structuredContent"]!["dirty"]!.GetValue<bool>()==false && replies[7]["structuredContent"]!["closed"]!.GetValue<bool>(),"MCP save & close");
Check(MapDocument.Open(Path.Combine(output,"windows-mcp-saved.xmind")).Sheets[0].Walk().Any(r=>r.Topic.Title=="MCP 编辑" && r.Topic.Link=="xmind:#right"),"MCP disk content");
Console.WriteLine("PASS MCP initialize, open, transactional edit, rollback, read, save and close");
