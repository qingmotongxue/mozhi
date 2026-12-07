using System.Text;
using System.Text.RegularExpressions;

namespace Mozhi.Core;

public sealed partial class MapDocument
{
    static readonly Regex MarkdownPunctuation = new(@"([\\\x60*_\[\]<>#~|])");
    static readonly Regex LeadingListMarker = new(@"^(\s*(?:[0-9]{1,9})?)([+.)-])(?=\s|$)");

    static string MarkdownText(string text)
    {
        var line = MarkdownPunctuation.Replace(text.ReplaceLineEndings(" "), @"\$1");
        return LeadingListMarker.Replace(line, @"$1\$2");
    }

    public void ExportMarkdown(string path)
    {
        path = Path.GetFullPath(path);
        if (!Path.GetExtension(path).Equals(".md", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("文件名需以 .md 结尾。");

        var temporary = Path.Combine(Path.GetDirectoryName(path)!, "." + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            using (var writer = new StreamWriter(file, new UTF8Encoding(false)) { NewLine = "\n" })
            {
                var first = true;
                foreach (var sheet in Sheets)
                {
                    if (!first) writer.Write("\n---\n\n");
                    first = false;
                    writer.WriteLine("# " + (sheet.Title.Length == 0 ? "未命名画布" : MarkdownText(sheet.Title)));
                    writer.WriteLine();
                    WriteMarkdownTopic(writer, sheet.Root, "");
                }
            }
            File.Move(temporary, path, overwrite: true);
        }
        finally { if (File.Exists(temporary)) File.Delete(temporary); }
    }

    static void WriteMarkdownTopic(TextWriter writer, Topic topic, string indent)
    {
        var title = MarkdownText(topic.Title.Length == 0 ? "未命名主题" : topic.Title);
        if (Uri.TryCreate(topic.Link, UriKind.Absolute, out var url) && url.Scheme is "http" or "https" && url.Host.Length > 0)
            title = $"[{title}](<{url.AbsoluteUri}>)";
        var labels = topic.Labels;
        if (labels.Length != 0) title += " · " + string.Join("、", labels.Select(MarkdownText));
        writer.WriteLine(indent + "- " + title);

        var note = topic.StoredPlainNote;
        if (string.IsNullOrEmpty(note) && topic.HasRichNotes) note = topic.ReadRichNote().PlainText;
        note = note?.ReplaceLineEndings("\n").Trim('\n');
        if (!string.IsNullOrEmpty(note))
            foreach (var line in note.Split('\n'))
                writer.WriteLine(indent + "  >" + (line.Length == 0 ? "" : " " + line));

        foreach (var group in new[] { "attached", "detached", "summary" })
            foreach (var child in topic.Children(group))
                WriteMarkdownTopic(writer, child, indent + "  ");
    }
}
