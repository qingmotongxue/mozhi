using System.Diagnostics;
using System.Windows.Forms.Integration;
using Mozhi.Core;
using W = System.Windows;
using C = System.Windows.Controls;
using D = System.Windows.Documents;
using I = System.Windows.Input;
using M = System.Windows.Media;

namespace Mozhi.Windows;

internal sealed class RichNoteEditor : ElementHost
{
    readonly C.RichTextBox box = new() { VerticalScrollBarVisibility=C.ScrollBarVisibility.Auto, AcceptsTab=false,
        IsDocumentEnabled=true, MinHeight=44, FontSize=14 };
    readonly C.DockPanel addressBar = new() { Visibility=W.Visibility.Collapsed };
    readonly C.TextBox address = new() { MinWidth=48, ToolTip="https://…" };
    D.TextPointer? linkStart, linkEnd;
    bool loading;
    public bool Modified { get; private set; }

    public RichNoteEditor()
    {
        Dock=DockStyle.Fill;
        var layout = new C.DockPanel();
        var tools = new C.WrapPanel { Margin=new W.Thickness(0,0,0,5) };
        void Format(string name,string help,I.RoutedUICommand cmd)
        {
            var b=Button(name,help); b.Command=cmd; b.CommandTarget=box; tools.Children.Add(b);
        }
        Format("B","粗体（Ctrl+B）",D.EditingCommands.ToggleBold);
        Format("I","斜体（Ctrl+I）",D.EditingCommands.ToggleItalic);
        Format("U","下划线（Ctrl+U）",D.EditingCommands.ToggleUnderline);
        Format("• 列表","项目符号列表",D.EditingCommands.ToggleBullets);
        Format("1. 列表","编号列表",D.EditingCommands.ToggleNumbering);
        var link=Button("链接","编辑所选文字的链接（Ctrl+K）");
        link.Click+=(_,_)=>EditLink(); tools.Children.Add(link);
        C.DockPanel.SetDock(tools,C.Dock.Top); layout.Children.Add(tools);
        var apply=Button("应用","应用链接"); apply.Click+=(_,_)=>ApplyLink(false);
        var remove=Button("移除","移除所选文字的链接"); remove.Click+=(_,_)=>ApplyLink(true);
        C.DockPanel.SetDock(remove,C.Dock.Right); C.DockPanel.SetDock(apply,C.Dock.Right);
        addressBar.Children.Add(remove); addressBar.Children.Add(apply); addressBar.Children.Add(address);
        C.DockPanel.SetDock(addressBar,C.Dock.Top); layout.Children.Add(addressBar); layout.Children.Add(box);
        box.TextChanged+=(_,_)=>{ if (!loading) Modified=true; };
        box.PreviewKeyDown+=(_,e)=>{ if (e.Key==I.Key.K && I.Keyboard.Modifiers==I.ModifierKeys.Control) { EditLink(); e.Handled=true; } };
        address.PreviewKeyDown+=(_,e)=>{
            if (e.Key==I.Key.Enter) { ApplyLink(false); e.Handled=true; }
            if (e.Key==I.Key.Escape) { CloseLink(); e.Handled=true; }
        };
        box.AddHandler(D.Hyperlink.RequestNavigateEvent,new System.Windows.Navigation.RequestNavigateEventHandler((_,e)=>{
            if (NoteStyle.WebLink(e.Uri?.ToString()) is { } url) Process.Start(new ProcessStartInfo(url){UseShellExecute=true});
            e.Handled=true;
        }));
        W.Automation.AutomationProperties.SetName(box,"富文本笔记");
        W.Automation.AutomationProperties.SetName(address,"笔记链接地址");
        Child=layout;
    }

    static C.Button Button(string name,string help)
    {
        var button=new C.Button { Content=name, ToolTip=help, Focusable=false, Padding=new W.Thickness(4,1,4,1), Margin=new W.Thickness(0,0,2,2) };
        W.Automation.AutomationProperties.SetName(button,help);
        return button;
    }
    public void FocusText() => box.Focus();
    public void LoadNote(RichNote note)
    {
        loading=true;
        try
        {
            addressBar.Visibility=W.Visibility.Collapsed; linkStart=linkEnd=null;
            var document=new D.FlowDocument { PagePadding=new W.Thickness(5), FontFamily=new M.FontFamily("Microsoft YaHei UI"), FontSize=14 };
            D.List? list=null;
            string? previous=null;
            foreach (var line in note.Lines)
            {
                var p=new D.Paragraph { Margin=new W.Thickness(0,0,0,3) };
                foreach (var run in line.Runs)
                {
                    var text=new D.Run(run.Text);
                    if (run.Style.Bold) text.FontWeight=W.FontWeights.Bold;
                    if (run.Style.Italic) text.FontStyle=W.FontStyles.Italic;
                    if (run.Style.Underline) text.TextDecorations=W.TextDecorations.Underline;
                    if (NoteStyle.WebLink(run.Style.Link) is { } uri)
                        p.Inlines.Add(new D.Hyperlink(text){NavigateUri=new Uri(uri)});
                    else p.Inlines.Add(text);
                }
                if (line.ListKind is "ordered" or "bullet")
                {
                    if (list is null || previous!=line.ListKind)
                    {
                        list=new D.List { MarkerStyle=line.ListKind=="ordered"?W.TextMarkerStyle.Decimal:W.TextMarkerStyle.Disc,
                            Margin=new W.Thickness(0), Padding=new W.Thickness(24,0,0,0) };
                        document.Blocks.Add(list);
                    }
                    list.ListItems.Add(new D.ListItem(p));
                }
                else { list=null; document.Blocks.Add(p); }
                previous=line.ListKind;
            }
            if (document.Blocks.Count==0) document.Blocks.Add(new D.Paragraph());
            box.Document=document;
            Modified=false;
        }
        finally { loading=false; }
    }

    // Keep the text positions as well as the style runs so a link can cover part of a word or span paragraphs.
    RichNote Read(D.TextPointer? start,D.TextPointer? end,string? target)
    {
        var note=new RichNote();
        void Paragraph(D.Paragraph p,string? kind)
        {
            var line=new NoteLine { ListKind=kind }; note.Lines.Add(line);
            void Inline(D.Inline inline,string? url,bool underline)
            {
                if (inline is D.Hyperlink link) url=NoteStyle.WebLink(link.NavigateUri?.ToString());
                if (inline is D.Underline || inline is not D.Hyperlink && inline.TextDecorations?.Any(x=>x.Location==W.TextDecorationLocation.Underline)==true) underline=true;
                if (inline is D.Span span) { foreach (var part in span.Inlines) Inline(part,url,underline); }
                else if (inline is D.LineBreak)
                {
                    line=new NoteLine { ListKind=kind }; note.Lines.Add(line);
                }
                else if (inline is D.Run run)
                {
                    var style=new NoteStyle(run.FontWeight.ToOpenTypeWeight()>=600,run.FontStyle!=W.FontStyles.Normal,underline,url);
                    int Offset(D.TextPointer pos) => pos.CompareTo(run.ContentStart)<=0?0:pos.CompareTo(run.ContentEnd)>=0?run.Text.Length:run.ContentStart.GetOffsetToPosition(pos);
                    if (start is null || end is null || start.CompareTo(run.ContentEnd)>=0 || end.CompareTo(run.ContentStart)<=0) line.Append(run.Text,style);
                    else
                    {
                        int first=Offset(start),last=Offset(end);
                        line.Append(run.Text[..first],style); line.Append(run.Text[first..last],style with { Link=target }); line.Append(run.Text[last..],style);
                    }
                }
            }
            foreach (var inline in p.Inlines) Inline(inline,null,false);
        }
        void Blocks(D.BlockCollection blocks,string? kind)
        {
            foreach (var block in blocks)
            {
                if (block is D.Paragraph p) Paragraph(p,kind);
                else if (block is D.List list)
                    foreach (var item in list.ListItems) Blocks(item.Blocks,list.MarkerStyle is W.TextMarkerStyle.Decimal or W.TextMarkerStyle.LowerLatin or W.TextMarkerStyle.UpperLatin or W.TextMarkerStyle.LowerRoman or W.TextMarkerStyle.UpperRoman?"ordered":"bullet");
                else if (block is D.Section section) Blocks(section.Blocks,kind);
                else if (block is D.Table table)
                    foreach (var group in table.RowGroups) foreach (var row in group.Rows) foreach (var cell in row.Cells) Blocks(cell.Blocks,kind);
            }
        }
        Blocks(box.Document.Blocks,null);
        return note;
    }
    public RichNote ReadNote() => Read(null,null,null);

    void EditLink()
    {
        linkStart=box.Selection.Start; linkEnd=box.Selection.End;
        D.Hyperlink? current=null;
        for (var item=linkStart.Parent as W.FrameworkContentElement; item is not null; item=item.Parent as W.FrameworkContentElement)
            if (item is D.Hyperlink hyperlink) { current=hyperlink; break; }
        if (box.Selection.IsEmpty && current is not null) { linkStart=current.ContentStart; linkEnd=current.ContentEnd; }
        address.Text=current?.NavigateUri?.ToString() ?? ""; address.ToolTip="https://…"; address.ClearValue(C.Control.BorderBrushProperty);
        addressBar.Visibility=W.Visibility.Visible; address.Focus(); address.SelectAll();
    }
    void CloseLink() { addressBar.Visibility=W.Visibility.Collapsed; linkStart=linkEnd=null; box.Focus(); }
    public bool FinishLink() => addressBar.Visibility!=W.Visibility.Visible || ApplyLink(string.IsNullOrWhiteSpace(address.Text));
    bool ApplyLink(bool remove)
    {
        if (linkStart is null || linkEnd is null) return true;
        string? uri=remove?null:NoteStyle.WebLink(address.Text.Trim());
        if (!remove && uri is null) { address.BorderBrush=M.Brushes.Firebrick; address.ToolTip="请输入 http 或 https 网址"; address.Focus(); return false; }
        if (linkStart.CompareTo(linkEnd)==0)
        {
            if (uri is null) { CloseLink(); return true; }
            var insertion=linkStart.GetInsertionPosition(D.LogicalDirection.Forward);
            var inserted=new D.Run(uri,insertion);
            linkStart=inserted.ContentStart; linkEnd=inserted.ContentEnd;
        }
        int offset=box.Document.ContentStart.GetOffsetToPosition(linkEnd);
        var note=Read(linkStart,linkEnd,uri);
        LoadNote(note); Modified=true;
        box.CaretPosition=box.Document.ContentStart.GetPositionAtOffset(Math.Min(offset,box.Document.ContentStart.GetOffsetToPosition(box.Document.ContentEnd))) ?? box.Document.ContentEnd;
        CloseLink(); return true;
    }
}
