using System.Diagnostics;
using System.Text.Json;
using Mozhi.Core;

namespace Mozhi.Windows;

internal sealed partial class EditorWindow : Form
{
    static readonly Color Paper = Color.FromArgb(250,250,246), Ink = Color.FromArgb(32,55,46), Green = Color.FromArgb(35,106,79);
    static readonly string RecentPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Mozhi", "recent.json");
    readonly MapCanvas canvas = new();
    readonly TreeView outline = new() { Dock = DockStyle.Fill, BorderStyle = BorderStyle.None, HideSelection = false, ShowLines = false, FullRowSelect = true, ItemHeight = 25 };
    readonly ListBox recent = new() { Dock = DockStyle.Fill, BorderStyle = BorderStyle.None, IntegralHeight = false, DisplayMember = "Label" };
    readonly Panel inspector = new() { Dock = DockStyle.Right, Width = 264, BackColor = Paper, Visible = false };
    readonly RichNoteEditor note = new();
    readonly TextBox tags = new() { Dock = DockStyle.Fill }, link = new() { Dock = DockStyle.Fill };
    readonly FlowLayoutPanel tabs = new() { Dock = DockStyle.Fill, AutoScroll = true, WrapContents = false, Padding = new Padding(5,3,0,0) };
    readonly Label zoomLabel = new() { Text = "100%", AutoSize = true, Margin = new Padding(4,9,4,0) };
    readonly Label feedback = new() { AutoSize = true, ForeColor = Green, Margin = new Padding(8,9,0,0) };
    readonly System.Windows.Forms.Timer clearFeedback = new() { Interval = 3800 };
    readonly Dictionary<string,TreeNode> treeNodes = [];
    readonly List<string> recentPaths = [];
    readonly List<State> undo = [], redo = [];
    readonly TabControl sideTabs = new() { Dock = DockStyle.Left, Width = 205, AccessibleName = "导航" };
    MapDocument doc = MapDocument.Create();
    string sheetId = "", selected = "", shownId = "", initialTags = "", initialLink = "";
    RichNote initialNote = new();
    int serial, revision, savedRevision;
    bool rebuilding;
    record State(byte[] Content, string Sheet, string Topic, int Revision, HashSet<string> Images);
    record RecentFile(string Path) { public string Label => System.IO.Path.GetFileNameWithoutExtension(Path); }

    public EditorWindow(string? startup)
    {
        Text = "墨枝";
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(1120,700);
        MinimumSize = new Size(790,460);
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font("Microsoft YaHei UI", 9);
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        BackColor = Paper; ForeColor = Ink;
        BuildChrome();
        ReadRecent();
        SetDocument(doc);
        Shown += (_,_) => {
            if (startup is not null) OpenFile(startup);
            else if (recentPaths.Count > 0) sideTabs.SelectedIndex = 1;
            canvas.Focus();
        };
        FormClosing += (_,e) => e.Cancel = !MayLeave();
    }

    Sheet Current => doc.GetSheet(sheetId);
    Topic ActiveTopic => Current.Find(selected).Topic;
    bool Dirty => revision != savedRevision;

    static Button ButtonFor(string text, Action act, bool primary = false)
    {
        var b = new Button { Text = text, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, FlatStyle = FlatStyle.Flat,
            Margin = new Padding(2,2,2,2), Padding = new Padding(5,2,5,2), BackColor = primary ? Green : Paper,
            ForeColor = primary ? Color.White : Ink, UseVisualStyleBackColor = false, AccessibleName = text };
        b.FlatAppearance.BorderSize = 0;
        b.Click += (_,_) => act();
        return b;
    }

    void BuildChrome()
    {
        var tool = new FlowLayoutPanel { Dock=DockStyle.Top, Height=43, Padding=new Padding(4,3,0,0), AutoScroll=true, WrapContents=false };
        void Tool(string name,Action act,bool primary=false) => tool.Controls.Add(ButtonFor(name,act,primary));
        Tool("新建",New); Tool("打开",ChooseOpen);
        var fileMenu = new ContextMenuStrip();
        fileMenu.Items.Add("另存为…",null,(_,_)=>Save(true));
        fileMenu.Items.Add("导出为 Markdown (.md)…",null,(_,_)=>Save(true, markdown: true));
        fileMenu.Items.Add("最近打开",null,(_,_)=>sideTabs.SelectedIndex=1);
        var saveButton = ButtonFor("保存",()=>Save(false));
        saveButton.ContextMenuStrip = fileMenu;
        var saveOptions = ButtonFor("▾",()=>fileMenu.Show(saveButton, new Point(0,saveButton.Height)));
        saveOptions.AccessibleName = "保存与导出";
        tool.Controls.Add(saveButton);
        tool.Controls.Add(saveOptions);
        Tool("＋ 子主题",()=>Add(false),true); Tool("同级主题",()=>Add(true)); Tool("折叠 / 展开",()=>Toggle(selected));
        var layouts = new ContextMenuStrip();
        foreach (var (name,value) in new[] { ("双向导图","org.xmind.ui.map.unbalanced"), ("向右逻辑图","org.xmind.ui.logic.right"), ("向左逻辑图","org.xmind.ui.logic.left") })
            layouts.Items.Add(name,null,(_,_)=>{ if (CommitInputs() && Current.Root.Layout!=value) Change(()=>Current.Root.Layout=value,true); });
        var layoutButton=ButtonFor("布局",()=>{ });
        layoutButton.Click+=(_,_)=>layouts.Show(layoutButton,new Point(0,layoutButton.Height));
        tool.Controls.Add(layoutButton);
        BuildInsertTools(tool);
        Tool("主题信息",()=>ShowInspector(!inspector.Visible)); Tool("撤销",()=>History(undo,redo)); Tool("重做",()=>History(redo,undo));
        Tool("AI 连接",CopyConfiguration); tool.Controls.Add(feedback);
        clearFeedback.Tick += (_,_) => { clearFeedback.Stop(); feedback.Text = ""; };
        var bottom = new Panel { Dock = DockStyle.Bottom, Height = 52 };
        var zoom = new FlowLayoutPanel { Dock = DockStyle.Right, Width = 170, WrapContents = false, Padding = new Padding(0,4,0,0) };
        zoom.Controls.Add(ButtonFor("−",()=>canvas.ChangeZoom(1/1.15f))); zoom.Controls.Add(zoomLabel);
        zoom.Controls.Add(ButtonFor("＋",()=>canvas.ChangeZoom(1.15f))); zoom.Controls.Add(ButtonFor("全图",canvas.Fit));
        bottom.Controls.Add(tabs); bottom.Controls.Add(zoom);
        var outlinePage = new TabPage("大纲") { Padding = new Padding(5) };
        outlinePage.Controls.Add(outline);
        var recentPage = new TabPage("最近打开") { Padding = new Padding(5) };
        recentPage.Controls.Add(recent);
        sideTabs.TabPages.Add(outlinePage); sideTabs.TabPages.Add(recentPage);
        outline.AfterSelect += (_,e) => { if (!rebuilding && e.Node?.Tag is string id) SelectTopic(id,true); };
        recent.DoubleClick += (_,_) => OpenRecent();
        recent.KeyDown += (_,e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; OpenRecent(); } };
        BuildInspector();
        Controls.Add(canvas); Controls.Add(inspector); Controls.Add(sideTabs); Controls.Add(bottom); Controls.Add(tool);
        canvas.Selected += id => SelectTopic(id,false);
        canvas.Hovered += id => SelectTopic(id, false, revealInOutline: false);
        canvas.CanSelectOnHover += () => ActiveForm == this && !inspector.ContainsFocus && ActiveControl is not TextBoxBase;
        canvas.FoldRequested += Toggle;
        canvas.MoveRequested += (id, drop, position) => CommitInputs() && ChangeIf(() => Current.MoveTopic(id, drop, position));
        canvas.CreateFloating += position =>
        {
            if (!CommitInputs()) return;
            Change(() =>
            {
                var root = Current.Root;
                var names = root.Children("detached").Select(t => t.Title).ToHashSet();
                int number = 1;
                while (names.Contains($"自由主题 {number}")) number++;
                var topic = root.Insert($"自由主题 {number}", group: "detached");
                topic.SetPosition(new PointF(position.X - 48, position.Y - 19));
                selected = topic.Id;
            });
        };
        canvas.Renamed += (id,title) => { if (Current.Find(id).Topic.Title != title) Change(()=>Current.Find(id).Topic.Title=title); };
        canvas.ZoomChanged += () => zoomLabel.Text = $"{Math.Round(canvas.Zoom*100)}%";
        var menu = new ContextMenuStrip();
        menu.Items.Add("添加子主题",null,(_,_)=>Add(false));
        menu.Items.Add("添加同级主题",null,(_,_)=>Add(true));
        menu.Items.Add("重命名",null,(_,_)=>canvas.BeginRename());
        menu.Items.Add("主题信息",null,(_,_)=>ShowInspector(true));
        AddInsertItems(menu);
        menu.Items.Add("删除主题",null,(_,_)=>Delete());
        outline.NodeMouseClick += (_,e) => { if (e.Button == MouseButtons.Right) outline.SelectedNode = e.Node; };
        outline.ContextMenuStrip=menu;
    }

    void BuildInspector()
    {
        var panel = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), ColumnCount = 1, RowCount = 10 };
        panel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
        void AddRow(Control c, int row, bool fill = false)
        {
            panel.RowStyles.Add(fill ? new RowStyle(SizeType.Percent,100) : new RowStyle(SizeType.AutoSize));
            c.Margin = new Padding(0,3,0,3); panel.Controls.Add(c,0,row);
        }
        Label Caption(string text) => new() { Text=text, AutoSize=true, ForeColor=Ink };
        AddRow(Caption("主题笔记"),0); AddRow(note,1,true);
        AddRow(Caption("标签（用逗号分隔）"),2); AddRow(tags,3);
        AddRow(Caption("主题链接"),4); AddRow(link,5);
        var linkActions = new FlowLayoutPanel { AutoSize=true, Dock=DockStyle.Fill, WrapContents=true };
        linkActions.Controls.Add(ButtonFor("文件…",()=>PickLink(false))); linkActions.Controls.Add(ButtonFor("文件夹…",()=>PickLink(true)));
        linkActions.Controls.Add(ButtonFor("打开目标",OpenLink)); AddRow(linkActions,6);
        var topicTarget = new ComboBox { Dock = DockStyle.Fill, DropDownStyle = ComboBoxStyle.DropDownList, AccessibleName="选择链接目标主题" };
        topicTarget.DropDown += (_,_) => {
            topicTarget.BeginUpdate(); topicTarget.Items.Clear();
            foreach (var sheet in doc.Sheets) foreach (var row in sheet.Walk()) topicTarget.Items.Add(new LinkTarget(sheet.Title,row.Topic.Title,row.Topic.Id));
            topicTarget.EndUpdate();
        };
        topicTarget.SelectionChangeCommitted += (_,_)=> { if (topicTarget.SelectedItem is LinkTarget target) link.Text="xmind:#"+target.Id; };
        AddRow(Caption("链接到导图中的主题"),7); AddRow(topicTarget,8);
        AddRow(ButtonFor("完成",()=>ShowInspector(false),true),9);
        inspector.Controls.Add(panel);
    }
    record LinkTarget(string Sheet,string Title,string Id) { public override string ToString() => $"{Sheet}  ·  {Title}"; }

    void SetDocument(MapDocument next)
    {
        if (!ReferenceEquals(doc, next)) doc.Dispose();
        doc = next;
        sheetId = doc.Sheets[0].Id; selected = Current.Root.Id; shownId="";
        undo.Clear(); redo.Clear(); revision=savedRevision=serial=0;
        ShowDocument(true);
    }

    void ShowDocument(bool reset=false)
    {
        rebuilding = true;
        try
        {
            var sheet=Current;
            var expanded = treeNodes.Where(x=>x.Value.IsExpanded).Select(x=>x.Key).ToHashSet();
            treeNodes.Clear(); outline.BeginUpdate();
            try
            {
                outline.Nodes.Clear();
                foreach (var row in sheet.Walk())
                {
                    var node = new TreeNode(row.Topic.Title.Length==0?"未命名主题":row.Topic.Title) { Tag=row.Topic.Id };
                    treeNodes.Add(row.Topic.Id,node);
                    if (row.Parent is not null) treeNodes[row.Parent.Id].Nodes.Add(node);
                    else outline.Nodes.Add(node);
                }
                foreach (var id in expanded) if (treeNodes.TryGetValue(id,out var n)) n.Expand();
                if (outline.Nodes.Count>0) outline.Nodes[0].Expand();
                if (!treeNodes.ContainsKey(selected)) selected=sheet.Root.Id;
                outline.SelectedNode=treeNodes[selected];
            }
            finally { outline.EndUpdate(); }
            ShowTabs();
            canvas.Display(doc,sheet,selected,reset);
            ShowDetails();
            Caption();
        }
        finally { rebuilding=false; }
    }
    void Caption() => Text = $"{(Dirty ? "● " : "")}{(doc.FilePath is null?"未命名":Path.GetFileNameWithoutExtension(doc.FilePath))}  ·  墨枝";
    void ShowTabs()
    {
        tabs.SuspendLayout();
        try
        {
            while (tabs.Controls.Count != 0) tabs.Controls[0].Dispose();
            Label? active = null;
            foreach (var sheet in doc.Sheets)
            {
                bool current=sheet.Id==sheetId;
                string full=sheet.Title.Length==0?"未命名画布":sheet.Title;
                var tab=new Label { Text=full, AutoEllipsis=true, TextAlign=ContentAlignment.MiddleCenter,
                    Width=Math.Clamp(TextRenderer.MeasureText(full,Font).Width+18,64,180), Height=29, BackColor=current?Color.FromArgb(221,236,225):Paper,
                    ForeColor=Ink, AccessibleName=full, Margin=new Padding(2,2,2,0), Cursor=Cursors.Hand };
                tab.Click+=(_,_)=> { if (sheet.Id!=sheetId) Switch(sheet.Id); };
                tab.DoubleClick+=(_,_)=>RenameSheet(tab,sheet.Id);
                tabs.Controls.Add(tab);
                if (current) active=tab;
            }
            tabs.Controls.Add(ButtonFor("＋",()=>{ if (CommitInputs()) Change(()=> { var s=doc.AddSheet($"画布 {doc.Sheets.Count+1}"); sheetId=s.Id; selected=s.Root.Id; },true); }));
            if (active is not null) tabs.ScrollControlIntoView(active);
        }
        finally { tabs.ResumeLayout(true); }
    }
    void RenameSheet(Label tab,string id)
    {
        if (!CommitInputs() || tab.IsDisposed) return;
        var input = new InlineTitle { Text=doc.GetSheet(id).Title, Dock=DockStyle.Fill, BorderStyle=BorderStyle.FixedSingle };
        tab.Controls.Add(input);
        bool done=false;
        void Finish(bool apply)
        {
            if (done) return; done=true;
            var text=input.Text.Trim(); input.Dispose();
            if (apply && text!="" && doc.GetSheet(id).Title!=text) Change(()=>doc.GetSheet(id).Title=text);
        }
        input.KeyDown+=(_,e)=>{ if (!input.Composing && e.KeyCode is Keys.Enter or Keys.Escape) { e.SuppressKeyPress=true; Finish(e.KeyCode==Keys.Enter); } };
        input.LostFocus+=(_,_)=>Finish(true); input.SelectAll(); input.Focus();
    }

    void Switch(string id)
    {
        if (!CommitInputs()) return;
        sheetId=id; selected=Current.Root.Id; ShowDocument(true); canvas.Focus();
    }
    void SelectTopic(string id,bool center,bool revealInOutline = true)
    {
        if (rebuilding || !CommitInputs()) return;
        if (center) canvas.ClearObjectSelection();
        if (center)
        {
            var row = Current.Find(id);
            var ancestors = new List<Topic>();
            var sheet = Current;
            var parents = sheet.Walk().ToDictionary(x=>x.Topic.Id);
            for (var parent=row.Parent; parent is not null; parent=parents[parent.Id].Parent)
                if (parent.Folded) ancestors.Add(parent);
            if (ancestors.Count>0) Change(()=>ancestors.ForEach(p=>p.Folded=false));
        }
        selected=id; rebuilding=true;
        try
        {
            if (treeNodes.TryGetValue(id,out var n)) { outline.SelectedNode=n; if (revealInOutline) n.EnsureVisible(); }
            canvas.SelectTopic(id,center); ShowDetails();
        }
        finally { rebuilding=false; }
    }

    void ShowDetails()
    {
        if (!inspector.Visible) { shownId=""; return; }
        var t=ActiveTopic;
        shownId=t.Id;
        initialNote=t.ReadRichNote(); initialTags=string.Join("，",t.Labels); initialLink=t.Link;
        note.LoadNote(initialNote); tags.Text=initialTags; link.Text=initialLink;
        foreach (var combo in inspector.Controls.OfType<TableLayoutPanel>().SelectMany(p => p.Controls.OfType<ComboBox>())) combo.SelectedIndex=-1;
    }
    void ShowInspector(bool visible)
    {
        if (!CommitInputs()) return;
        inspector.Visible=visible; ShowDetails();
        if (visible) note.FocusText(); else canvas.Focus();
    }
    bool CommitInputs()
    {
        if (rebuilding) return true;
        canvas.FinishTitle(true);
        if (!inspector.Visible || shownId.Length==0) return true;
        if (!note.FinishLink()) return false;
        var noteValue=note.Modified ? note.ReadNote() : initialNote; var labelText=tags.Text; var href=link.Text.Trim();
        bool changeNote=note.Modified && !noteValue.SameAs(initialNote), changeLabels=labelText!=initialTags, changeLink=href!=initialLink;
        if (!changeNote && !changeLabels && !changeLink) return true;
        if (changeLink && !Topic.SupportedLink(href)) { Notice("请填写网址、文件 URI 或主题链接。"); link.Focus(); return false; }
        var t=Current.Find(shownId).Topic;
        return Change(()=>{
            if (changeNote) t.SetRichNote(noteValue);
            if (changeLabels) t.Labels=labelText.Split([',','，','、',';','；','\r','\n'],StringSplitOptions.RemoveEmptyEntries);
            if (changeLink) t.ReplaceLink(href);
        });
    }

    State Snapshot() => new(doc.Snapshot(),sheetId,selected,revision,doc.ImageReferences());
    void RetainImages() => doc.RetainHistoryAssets(undo.Concat(redo).SelectMany(s=>s.Images));
    static void Push(List<State> list,State state)
    {
        list.Add(state);
        while (list.Count>1 && (list.Count>24 || list.Sum(x=>(long)x.Content.Length)>32*1024*1024)) list.RemoveAt(0);
    }
    void Restore(State s) { doc.Restore(s.Content); sheetId=s.Sheet; selected=s.Topic; revision=s.Revision; }
    bool Change(Action action,bool reset=false) => ChangeIf(() => { action(); return true; }, reset);
    bool ChangeIf(Func<bool> action,bool reset=false)
    {
        var before=Snapshot();
        try { if (!action()) return false; doc.Validate(); }
        catch(Exception e) { Restore(before); ShowDocument(); Error(e); return false; }
        Push(undo,before); redo.Clear(); revision=++serial; RetainImages();
        ShowDocument(reset);
        return true;
    }
    void History(List<State> from,List<State> to)
    {
        if (!CommitInputs() || from.Count==0) return;
        Push(to,Snapshot()); var state=from[^1]; from.RemoveAt(from.Count-1);
        var old=sheetId; Restore(state); RetainImages(); ShowDocument(sheetId!=old);
    }

    void Add(bool sibling)
    {
        if (!CommitInputs()) return;
        var row=Current.Find(selected);
        bool asSibling=sibling && row.Parent is not null;
        var parent=asSibling?row.Parent!:row.Topic;
        if (!Change(()=>{ parent.Folded=false; selected=parent.Insert(asSibling?"同级主题":"子主题",asSibling?row.Topic:null,asSibling?row.Group:"attached").Id; })) return;
        canvas.SelectTopic(selected,true); canvas.BeginRename();
    }
    void Delete()
    {
        if (!CommitInputs()) return;
        var row=Current.Find(selected);
        if (row.Parent is null) { Notice("中心主题不能删除"); return; }
        Change(()=>{ doc.DeleteTopic(Current,row); selected=row.Parent.Id; });
    }
    void Toggle(string id)
    {
        if (!CommitInputs()) return;
        var topic=Current.Find(id).Topic;
        if (topic.AllChildren().Any(child => child.Group != "detached"))
            Change(()=>{ topic.Folded=!topic.Folded; selected=id; });
    }

    void PickLink(bool folder)
    {
        if (folder)
        {
            using var dialog=new FolderBrowserDialog(); if (dialog.ShowDialog(this)==DialogResult.OK) link.Text=new Uri(dialog.SelectedPath).AbsoluteUri;
        }
        else
        {
            using var dialog=new OpenFileDialog(); if (dialog.ShowDialog(this)==DialogResult.OK) link.Text=new Uri(dialog.FileName).AbsoluteUri;
        }
    }
    void OpenLink()
    {
        if (!CommitInputs()) return;
        string target=ActiveTopic.Link;
        try
        {
            if (target.StartsWith("xmind:#"))
            {
                var id=target[7..];
                foreach (var sheet in doc.Sheets)
                    if (sheet.Walk().Any(row=>row.Topic.Id==id)) { if (sheet.Id!=sheetId) Switch(sheet.Id); SelectTopic(id,true); return; }
                Notice("链接的主题已不存在"); return;
            }
            if (Topic.EmbeddedPath(target) is { } attachment)
            {
                using var picker = new SaveFileDialog { FileName=Path.GetFileName(attachment), Filter="所有文件|*.*", OverwritePrompt=true };
                if (picker.ShowDialog(this)!=DialogResult.OK) return;
                if (string.Equals(picker.FileName, doc.FilePath, StringComparison.OrdinalIgnoreCase))
                    throw new IOException("请为附件选择其他文件名。");
                var data=doc.ReadAsset(attachment,128L*1024*1024) ?? throw new IOException("附件缺失或超过 128 MB。");
                File.WriteAllBytes(picker.FileName,data); Notice("附件已另存"); return;
            }
            if (!Uri.TryCreate(target,UriKind.Absolute,out var uri)) { Notice("此主题没有可打开的链接"); return; }
            if (uri.Scheme is "http" or "https") Process.Start(new ProcessStartInfo(uri.AbsoluteUri){UseShellExecute=true});
            else if (uri.IsFile && !uri.IsUnc)
            {
                var path=uri.LocalPath;
                if (!File.Exists(path) && !Directory.Exists(path)) { Notice("此电脑上找不到该文件"); return; }
                Process.Start(new ProcessStartInfo("explorer.exe") { Arguments=Directory.Exists(path)?$"\"{path}\"":$"/select,\"{path}\"", UseShellExecute=false });
            }
            else Notice("此链接保存在原导图中");
        }
        catch(Exception e) { Error(e); }
    }

    void New() { if (MayLeave()) { SetDocument(MapDocument.Create()); sideTabs.SelectedIndex=0; canvas.Focus(); } }
    void ChooseOpen()
    {
        using var picker=new OpenFileDialog { Filter="XMind 思维导图 (*.xmind)|*.xmind", CheckFileExists=true };
        if (picker.ShowDialog(this)==DialogResult.OK) OpenFile(picker.FileName);
    }
    void OpenFile(string path)
    {
        try
        {
            var full=Path.GetFullPath(path);
            if (string.Equals(full,doc.FilePath,StringComparison.OrdinalIgnoreCase)) { sideTabs.SelectedIndex=0; return; }
            if (!MayLeave()) return;
            var next=MapDocument.Open(full);
            SetDocument(next); Remember(full); sideTabs.SelectedIndex=0; canvas.Focus();
        }
        catch(Exception e) { Error(e); }
    }
    bool Save(bool saveAs, bool markdown = false)
    {
        if (!CommitInputs()) return false;
        var path = doc.FilePath;
        bool recover = false;
        try
        {
            if (!saveAs && path is not null)
            {
                try { return SaveWorkbook(path); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                {
                    // Save As reads the open workbook, even if its previous folder is gone or locked.
                    recover = true;
                }
            }
            var extension = markdown ? "md" : "xmind";
            var stem = path is null ? "未命名" : Path.GetFileNameWithoutExtension(path);
            using var picker = new SaveFileDialog
            {
                Title = recover ? "原文件已变化或无法写入，请选择新位置保存导图" : "另存为",
                Filter = "XMind 导图 (*.xmind)|*.xmind|Markdown 大纲 (*.md)|*.md",
                FilterIndex = markdown ? 2 : 1, DefaultExt = extension, AddExtension = true, OverwritePrompt = true,
                FileName = stem + (recover ? "-副本." : ".") + extension,
                InitialDirectory = recover ? Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments)
                                           : Path.GetDirectoryName(path) ?? ""
            };
            picker.FileOk += (_, e) =>
            {
                var expected = picker.FilterIndex == 2 ? ".md" : ".xmind";
                if (Path.GetExtension(picker.FileName).Equals(expected, StringComparison.OrdinalIgnoreCase)) return;
                e.Cancel = true;
                MessageBox.Show("所选格式的文件名需以 " + expected + " 结尾。", "墨枝", MessageBoxButtons.OK, MessageBoxIcon.Information);
            };
            if (picker.ShowDialog(this) != DialogResult.OK) return false;
            if (picker.FilterIndex == 1) return SaveWorkbook(picker.FileName);
            doc.ExportMarkdown(picker.FileName);
            Notice("已导出 Markdown");
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            Notice("保存失败，修改仍在窗口中。请按 Ctrl+Shift+S 选择其他位置。");
            return false;
        }
        catch(Exception e) { Error(e); return false; }
    }
    bool SaveWorkbook(string path)
    {
        doc.Save(path);
        savedRevision = revision;
        Remember(path);
        Caption();
        Notice("已保存");
        return true;
    }
    bool MayLeave()
    {
        if (!CommitInputs()) return false;
        if (!Dirty) return true;
        var answer=MessageBox.Show(this,"保存当前导图的修改吗？","墨枝",MessageBoxButtons.YesNoCancel,MessageBoxIcon.Question);
        return answer==DialogResult.No || (answer==DialogResult.Yes && Save(false) && !Dirty);
    }

    void ReadRecent()
    {
        try { if (File.Exists(RecentPath)) recentPaths.AddRange((JsonSerializer.Deserialize<string[]>(File.ReadAllText(RecentPath))??[]).Where(p=>!string.IsNullOrWhiteSpace(p)).Take(30)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
        UpdateRecent();
    }
    void Remember(string path)
    {
        recentPaths.RemoveAll(p=>p.Equals(path,StringComparison.OrdinalIgnoreCase));
        recentPaths.Insert(0,path);
        if (recentPaths.Count>30) recentPaths.RemoveRange(30,recentPaths.Count-30);
        UpdateRecent();
        string temp=RecentPath+"."+Guid.NewGuid().ToString("N")+".tmp";
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(RecentPath)!);
            File.WriteAllText(temp,JsonSerializer.Serialize(recentPaths)); File.Move(temp,RecentPath,true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Notice("最近打开列表暂时无法保存"); }
        finally { try { File.Delete(temp); } catch(IOException) { } catch(UnauthorizedAccessException) { } }
    }
    void UpdateRecent()
    {
        recent.Items.Clear();
        foreach (var path in recentPaths) recent.Items.Add(new RecentFile(path));
    }
    void OpenRecent() { if (recent.SelectedItem is RecentFile item) OpenFile(item.Path); }
    void CopyConfiguration()
    {
        try
        {
            var config=new { mcpServers=new { mozhi=new { command=Environment.ProcessPath, args=new[]{"--mcp"} } } };
            Clipboard.SetText(JsonSerializer.Serialize(config,new JsonSerializerOptions { WriteIndented=true }));
            Notice("已复制 MCP 配置");
        }
        catch(Exception e) { Error(e); }
    }
    void Notice(string message) { feedback.Text=message; clearFeedback.Stop(); clearFeedback.Start(); }
    void Error(Exception e) => MessageBox.Show(this,e.Message,"墨枝",MessageBoxButtons.OK,MessageBoxIcon.Warning);

    protected override bool ProcessCmdKey(ref Message msg, Keys keys)
    {
        switch(keys)
        {
            case Keys.Control|Keys.O: ChooseOpen(); return true;
            case Keys.Control|Keys.N: New(); return true;
            case Keys.Control|Keys.S: Save(false); return true;
            case Keys.Control|Keys.Shift|Keys.S: Save(true); return true;
            case Keys.Control|Keys.D0: canvas.Fit(); return true;
        }
        if (!canvas.Focused && !outline.Focused) return base.ProcessCmdKey(ref msg,keys);
        switch(keys)
        {
            case Keys.Tab: Add(false); return true;
            case Keys.Enter: if (!canvas.Focused || !canvas.RenameSelectedObject()) Add(true); return true;
            case Keys.F2: case Keys.Space: canvas.BeginRename(); return true;
            case Keys.Delete: if (!canvas.Focused || !canvas.DeleteObject()) Delete(); return true;
            case Keys.Escape: canvas.CancelGesture(); return true;
            case Keys.Control|Keys.V: if (canvas.Focused && PasteImage()) return true; break;
            case Keys.Control|Keys.Z: History(undo,redo); return true;
            case Keys.Control|Keys.Y: History(redo,undo); return true;
            case Keys.Control|Keys.Add: case Keys.Control|Keys.Oemplus: canvas.ChangeZoom(1.15f); return true;
            case Keys.Control|Keys.Subtract: case Keys.Control|Keys.OemMinus: canvas.ChangeZoom(1/1.15f); return true;
            default: break;
        }
        return base.ProcessCmdKey(ref msg,keys);
    }
    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            clearFeedback.Dispose();
            doc.Dispose();
        }
        base.Dispose(disposing);
    }
}
