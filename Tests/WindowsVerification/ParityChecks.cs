using System.Drawing;
using System.IO.Compression;
using System.Text.Json.Nodes;
using System.Xml.Linq;
using Mozhi.Core;

internal static class ParityChecks
{
    static readonly byte[] Png=Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNQzvIHAAGQAN3PcLMiAAAAAElFTkSuQmCC");
    static void Check(bool valid,string message) { if (!valid) throw new InvalidDataException(message); }
    static RichNote Note()
    {
        var result=new RichNote();
        var first=new NoteLine(); first.Append("编辑",new(Bold:true)); first.Append("参考",new(Italic:true,Underline:true,Link:"https://example.org/notes"));
        var bullet=new NoteLine { ListKind="bullet" }; bullet.Append("要点",new());
        var ordered=new NoteLine { ListKind="ordered" }; ordered.Append("执行",new());
        result.Lines.AddRange([first,bullet,ordered]); return result;
    }
    public static void Run(string fixtures,string output)
    {
        foreach (bool right in new[] { true, false })
        {
            var target = new TopicDropTarget("branch", new RectangleF(100, 100, 90, 36), right, true, false);
            float edge = right ? 190 : 100;
            PointF Tip(float offset) => new(edge + (right ? offset : -offset), 118);
            var nearby = target.Candidate(Tip(38), 1, null);
            Check(nearby?.Drop.Placement == DropPlacement.Child, "child insertion from the outgoing side");
            Check(target.Candidate(Tip(55), 1, nearby?.Drop)?.Drop == nearby?.Drop, "stable branch-tip selection");
            Check(target.Candidate(Tip(64), 1, nearby?.Drop) == null, "leaving the target releases the branch");
            Check(target.Candidate(new PointF(right ? 76 : 214, 92), 1, null)?.Drop.Placement == DropPlacement.Before,
                  "sibling insertion from the connector gap");
            var wide = new RectangleF(right ? 196 : -86, 102, 180, 32);
            var grip = new PointF(right ? wide.Right - 6 : wide.Left + 6, 118);
            Check(target.Candidate(grip, 1, null) == null && target.EdgeContact(wide, grip, 1, null)?.Drop.Placement == DropPlacement.Child,
                  "edge contact attaches a wide topic without covering the parent");
        }
        foreach (string format in new[]{"modern","legacy"})
        {
            CheckSaveRecovery(fixtures, output, format);
            string file=Path.Combine(output,"parity-"+format+".xmind");
            var doc=MapDocument.Open(Path.Combine(fixtures,format+"-original.xmind")); var sheet=doc.Sheets[0];
            var root=sheet.Root; var a=root.Insert("双端笔记"); var b=root.Insert("关联目标");
            var free = root.Insert("跨端自由主题", group: "detached");
            free.SetPosition(new PointF(-115.25f, 86.5f));
            free.Insert("随主题拖动");
            free.SetPosition(new PointF(-109.25f, 89.5f));
            CheckBranchDrops(doc, sheet, a, b, free, Path.Combine(output, "docked-" + format + ".xmind"));
            var note=Note(); a.SetRichNote(note);
            string path=doc.ImportImage(a,Png,"image/png",1,1);
            Check(a.Image?.Width==1 && doc.ReadAsset(path,1000)!.SequenceEqual(Png),"pending image before save");
            a.ResizeImage(new(160,160));
            var frame=sheet.AddBoundary([a.Id,b.Id],"分组草稿");
            frame.Title="跨端外框";
            var rel=sheet.Connect(a.Id,b.Id); rel.Title="跨端关联";
            var handles=new CurveHandles(new(87,-42),new(-60,31)); rel.SetHandles(handles);
            Check(sheet.Connect(a.Id,b.Id).Id==rel.Id,"existing relationship");
            try { sheet.AddBoundary([root.Id,a.Id]); throw new Exception("invalid selection accepted"); } catch(ArgumentException) {}
            var oldRange=frame.Range!.Value;
            var before=root.Insert("插入在框前",root.Children()[0]);
            Check(frame.Range!.Value.First==oldRange.First+1,"sibling range on insert");
            doc.DeleteTopic(sheet,sheet.Find(before.Id));
            Check(frame.Range==oldRange,"boundary restored after deleting preceding sibling");
            doc.Save(file);
            doc=MapDocument.Open(file); sheet=doc.Sheets[0]; a=sheet.Find(a.Id).Topic;
            Check(note.SameAs(a.ReadRichNote()) && a.Notes==note.PlainText,"note styles, link, lists and plain fallback");
            var unchanged=doc.Snapshot(); a.SetRichNote(note);
            Check(doc.Snapshot().SequenceEqual(unchanged),"reapplying note preserves original markup");
            var restored=sheet.Relationships.Single(x=>x.Id==rel.Id);
            Check(restored.From==a.Id && restored.To==b.Id && restored.GetHandle(0)==handles.First && restored.GetHandle(1)==handles.Second,"relationship geometry");
            Check(doc.ReadAsset(path,1024)!.SequenceEqual(Png) && a.Image?.Width==160 && a.Image?.Height==160,"image data/dimensions");
            Check(sheet.Root.Boundaries.Single(x=>x.Id==frame.Id).Title=="跨端外框","boundary title");
            Manifest(file,path,format,true);
            var keep=doc.Snapshot(); doc.RetainHistoryAssets(doc.ImageReferences());
            a.RemoveImage(); restored.Remove(); sheet.Root.Boundaries.Single(x=>x.Id==frame.Id).Remove();
            var removed=doc.Snapshot();
            var historyFile=Path.Combine(output,"history-"+format+".xmind");
            doc.Save(historyFile);
            Manifest(historyFile,path,format,false);
            doc.Restore(keep); doc.Save(historyFile);
            Check(MapDocument.Open(historyFile).ReadAsset(path,1024)!.SequenceEqual(Png),"undo restores archived image after save");
            Manifest(historyFile,path,format,true);
            doc.Restore(removed); doc.Save(historyFile); Manifest(historyFile,path,format,false);
            var check=MapDocument.Open(historyFile);
            Check(check.Sheets[0].Find(a.Id).Topic.Image is null && check.Sheets[0].Relationships.All(r=>r.Id!=rel.Id),"redo removes annotation and image only");
            Console.WriteLine("PASS "+format+" editable rich notes, boundaries, curves, binary image/manifest and undo after saving");
        }
        var imported=MapDocument.Create();
        var plain=JsonNode.Parse(imported.Snapshot())!.AsArray();
        plain[0]!["rootTopic"]!["notes"]=new JsonObject { ["realHTML"]="<ul><li><p><b>已有格式</b></p></li></ul>" };
        imported.Restore(System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(plain));
        var importedNote=imported.Sheets[0].Root.ReadRichNote();
        Check(importedNote.Lines.Count==1 && importedNote.Lines[0].ListKind=="bullet" && importedNote.Lines[0].Runs[0].Style.Bold,"nested XHTML list paragraph");
        foreach(float aspect in new[]{.4f,1f,15f})
        {
            SizeF text=new(144,55), available=new(570,260), image=new(150,150*aspect);
            foreach(int sign in new[]{-1,1})
            {
                var small=ImageSizing.Drag(image,text,available,1.5f,new(-10_000*sign,-10_000*sign),sign,sign);
                var large=ImageSizing.Drag(image,text,available,1.5f,new(10_000*sign,10_000*sign),sign,sign);
                Check(Math.Abs(small.Size.Width-144)<.01 && Math.Abs(large.Size.Height/large.Size.Width-aspect)<.001,"minimum and aspect");
                Check((large.Size.Width+22)*large.Scale<=available.Width+.01 && (large.Size.Height+61)*large.Scale<=available.Height+.01,"canvas maximum");
            }
        }
        Console.WriteLine("PASS image resize bounds, portrait and landscape");
    }

    static void CheckSaveRecovery(string fixtures, string output, string format)
    {
        string folder = Directory.CreateDirectory(Path.Combine(output, format + "-recovery")).FullName;
        string path = Path.Combine(folder, "框架思维导图-222.xmind");
        string moved = Path.Combine(folder, "已移走.xmind");
        string resource = format == "modern" ? "resources/说明.txt" : "attachments/fixture.txt";
        File.Copy(Path.Combine(fixtures, format + "-original.xmind"), path, true);
        using var book = MapDocument.Open(path);
        var originalAsset = book.ReadAsset(resource, 1024)!;
        File.Move(path, moved, true);
        book.Sheets[0].Root.Title = "移动后继续编辑";
        Check(book.ReadAsset(resource, 1024)!.SequenceEqual(originalAsset), "read assets after moving original");
        string image = book.ImportImage(book.Sheets[0].Root, Png, "image/png", 20, 20);
        book.Save(path);
        using (var restored = MapDocument.Open(path))
        {
            Check(restored.Sheets[0].Root.Title == "移动后继续编辑" &&
                  restored.ReadAsset(resource, 1024)!.SequenceEqual(originalAsset), "recreate original with attachments");
        }
        File.Delete(path);
        book.Sheets[0].Root.Insert("删除后新增");
        var copy = Path.Combine(folder, "导图副本.xmind");
        book.Save(copy);
        using (var reopened = MapDocument.Open(copy))
        {
            Check(reopened.ReadAsset(image, 1024)!.SequenceEqual(Png) &&
                  reopened.ReadAsset(resource, 1024)!.SequenceEqual(originalAsset) &&
                  reopened.Sheets[0].Root.Children().Any(c => c.Title == "删除后新增"),
                  "save as after deletion preserves saved images, attachments and edits");
        }
        File.Copy(moved, copy, true);
        book.Sheets[0].Root.Title = "保留本地修改";
        try { book.Save(copy); throw new Exception("overwrote an external change"); }
        catch (IOException) { }
        Check(File.ReadAllBytes(copy).SequenceEqual(File.ReadAllBytes(moved)), "leave external content intact");
        try { book.Save(Path.Combine(folder, "目录不存在", "失败.xmind")); throw new Exception("missing directory"); }
        catch (DirectoryNotFoundException) { }
        Check(book.FilePath == copy, "failed save keeps document identity");
        book.Save(path);
        using var final = MapDocument.Open(path);
        Check(final.Sheets[0].Root.Title == "保留本地修改" && final.ReadAsset(image, 1024)!.SequenceEqual(Png),
              "save to a new destination after a conflict and failed retry");
        Console.WriteLine($"PASS {format} save recovery after move, delete, external replacement and missing folder");
    }

    static void CheckBranchDrops(MapDocument doc, Sheet sheet, Topic first, Topic second, Topic free, string output)
    {
        var original = free.Position!.Value;
        var detail = free.Children().Single();
        Check(sheet.MoveTopic(free.Id, new TopicDrop(first.Id, DropPlacement.Child, true), default), "dock a floating subtree");
        Check(sheet.Find(free.Id).Parent?.Id == first.Id && free.Position is null && free.Children().Single().Id == detail.Id,
              "retain the topic ID and children, clear its floating position");
        var snapshot = doc.Snapshot();
        Check(!sheet.MoveTopic(free.Id, new TopicDrop(detail.Id, DropPlacement.Child, true), default) &&
              snapshot.SequenceEqual(doc.Snapshot()), "reject cycles without side effects");
        Check(sheet.MoveTopic(free.Id, new TopicDrop(second.Id, DropPlacement.Before, true), default), "move from child to sibling");
        var siblings = sheet.Root.Children();
        int slot = siblings.FindIndex(t => t.Id == second.Id);
        bool leftReversed = sheet.Root.BalancedLayout && slot >= sheet.Root.RightCount(siblings.Count);
        Check(siblings[slot + (leftReversed ? 1 : -1)].Id == free.Id, "insert in the displayed gap");
        var frame = sheet.AddBoundary([free.Id], "跟随原主题");
        Check(sheet.MoveTopic(free.Id, new TopicDrop(second.Id, DropPlacement.After, true), default) &&
              frame.Range is { } range && sheet.Root.Children()[range.First].Id == free.Id,
              "the existing boundary still covers its topic after reordering");
        frame.Remove();
        doc.Save(output);
        var saved = MapDocument.Open(output).Sheets[0].Find(free.Id);
        Check(saved.Group == "attached" && saved.Topic.Position == null && saved.Topic.Children().Single().Id == detail.Id,
              "saved attachment and subtree survive reopening");
        Check(sheet.MoveTopic(free.Id, null, original) && sheet.Find(free.Id).Group == "detached" && free.Position == original,
              "dragging out restores the floating subtree");
    }

    static void Manifest(string file,string path,string format,bool present)
    {
        using var zip=ZipFile.OpenRead(file);
        Check((zip.GetEntry(path) is not null)==present,"archive image membership");
        Check(zip.Entries.Select(e=>e.FullName).Distinct().Count()==zip.Entries.Count,"duplicate ZIP members");
        using var stream=zip.GetEntry(format=="modern"?"manifest.json":"META-INF/manifest.xml")!.Open();
        string? mime=format=="modern"?JsonNode.Parse(stream)!["file-entries"]![path]?["media-type"]?.ToString():
            (string?)XDocument.Load(stream).Descendants().FirstOrDefault(e=>(string?)e.Attribute("full-path")==path)?.Attribute("media-type");
        Check(mime==(present?"image/png":null),"resource manifest");
    }
    public static void CheckMacReturn(string dir)
    {
        foreach (var format in new[]{"modern","legacy"})
        {
            var doc=MapDocument.Open(Path.Combine(dir,"mac-return-"+format+".xmind")); var sheet=doc.Sheets[0];
            var free = sheet.Root.Children("detached").Single(item => item.Title == "跨端自由主题");
            Check(free.Position == new PointF(-101.25f, 96.5f) && free.Children().Single().Title == "随主题拖动",
                  "Mac drag position and subtree return, " + format);
            var topic=sheet.Root.Children().Single(t=>t.Title=="双端笔记"); var rich=topic.ReadRichNote();
            var expected=Note(); expected.Lines[0].Append("已复核",new(Underline:true));
            Check(expected.SameAs(rich),"Mac rich note return, "+format+" "+rich.PlainText);
            Check(topic.Image is { Width:212,Height:212 } img && doc.ReadAsset(img.Path,1024)!.SequenceEqual(Png),"Mac image return");
            Check(sheet.Root.Boundaries.Any(b=>b.Title=="Mac 外框") && sheet.Relationships.Any(r=>r.Title=="Mac 关联" && r.GetHandle(0)==new PointF(99,-42)),"Mac annotations return");
        }
        Console.WriteLine("PASS Windows reread of macOS-edited notes, boundaries, curves and images in both formats");
    }
}
