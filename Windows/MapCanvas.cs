using System.Drawing.Drawing2D;
using System.Drawing.Text;
using Mozhi.Core;

namespace Mozhi.Windows;

internal sealed class InlineTitle : TextBox
{
    public bool Composing { get; private set; }
    protected override void WndProc(ref Message message)
    {
        if (message.Msg == 0x10D) Composing = true;
        base.WndProc(ref message);
        if (message.Msg == 0x10E) Composing = false;
    }
}

internal sealed partial class MapCanvas : Control
{
    sealed class Box(Topic topic, int level, int color)
    {
        public readonly Topic Topic = topic;
        public readonly string Id = topic.Id;
        public readonly int Level = level, Color = color;
        public readonly List<Box> Children = [];
        public Box? Parent;
        public string Group = "attached";
        public bool Floating => Parent is null && Group == "detached";
        public string Title = "", Labels = "";
        public float Width, Height, TitleHeight, Span, Before, After;
        public SizeF TextSize;
        public (string Path, float Width, float Height)? Image;
        public int Hidden, Side = 1;
        public RectangleF Bounds;
    }

    static readonly Color Paper = Color.FromArgb(251,250,245), Ink = Color.FromArgb(30,54,45), Green = Color.FromArgb(33,103,77);
    static readonly Color[] Branch = [Color.FromArgb(106,154,130), Color.FromArgb(112,150,188), Color.FromArgb(160,166,111), Color.FromArgb(190,145,110), Color.FromArgb(161,135,175)];
    readonly Font rootFont = new("Microsoft YaHei UI", 21, FontStyle.Bold, GraphicsUnit.Pixel);
    readonly Font branchFont = new("Microsoft YaHei UI", 15, FontStyle.Bold, GraphicsUnit.Pixel);
    readonly Font leafFont = new("Microsoft YaHei UI", 14, GraphicsUnit.Pixel);
    readonly Font smallFont = new("Microsoft YaHei UI", 11, GraphicsUnit.Pixel);
    readonly StringFormat centered = new() { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
    readonly Dictionary<string,Box> boxes = [];
    readonly List<Box> floatingRoots = [];
    readonly List<(Box Parent, Box Child)> lines = [];
    MapDocument? document;
    readonly Dictionary<string, Bitmap?> pictures = [];
    readonly Queue<string> pictureOrder = [];
    long cachedPixels;
    Sheet? sheet;
    string selected = "";
    Box? root;
    float zoom = 1;
    PointF pan;
    Point last, pressAt;
    bool dragged, panDown, invalidScene = true;
    InlineTitle? editor;
    string? editingId;
    string draft = "";

    public event Action<string>? Selected;
    public event Action<string>? Hovered;
    public event Action<string, string>? Renamed;
    public event Action<string>? FoldRequested;
    public event Action<PointF>? CreateFloating;
    public event Func<string, TopicDrop?, PointF, bool>? MoveRequested;
    public event Func<bool>? CanSelectOnHover;
    public event Action? ZoomChanged;
    public float Zoom => zoom;
    float ScaleFactor => DeviceDpi / 96f * zoom;
    PointF Center => new(ClientSize.Width / 2f + pan.X, ClientSize.Height / 2f + pan.Y);
    PointF World(PointF p) => new((p.X - Center.X) / ScaleFactor, (p.Y - Center.Y) / ScaleFactor);
    PointF ScreenPoint(PointF p) => new(Center.X + p.X * ScaleFactor, Center.Y + p.Y * ScaleFactor);

    public MapCanvas()
    {
        Dock = DockStyle.Fill;
        BackColor = Paper;
        TabStop = true;
        DoubleBuffered = true;
        SetStyle(ControlStyles.ResizeRedraw | ControlStyles.Selectable | ControlStyles.StandardDoubleClick, true);
        AccessibleName = "思维导图画布";
    }

    public void Display(MapDocument doc, Sheet value, string selectedId, bool reset)
    {
        if (topicDrag != null) CancelGesture();
        if (document != doc || sheet?.Id != value.Id)
        {
            ClearObjectSelection();
            previousClick = null;
        }
        hoverFold = null;
        if (document != doc) { ClearPictures(); document = doc; }
        sheet = value; selected = selectedId; invalidScene = true;
        if (reset) { zoom = 1; pan = PointF.Empty; ZoomChanged?.Invoke(); }
        Invalidate();
    }

    public void SelectTopic(string id, bool center = false)
    {
        selected = id;
        if (center && IsHandleCreated)
        {
            using var g = CreateGraphics();
            LayoutIfNeeded(g);
            if (boxes.TryGetValue(id, out var b)) pan = new(-MidX(b) * ScaleFactor, -MidY(b) * ScaleFactor);
        }
        Invalidate();
    }

    static float MidX(Box b) => b.Bounds.Left + b.Width / 2;
    static float MidY(Box b) => b.Bounds.Top + b.Height / 2;
    Font Face(int level) => level switch { 0 => rootFont, 1 => branchFont, _ => leafFont };
    Box Measure(Graphics g, Topic t, int level, int color)
    {
        var b = new Box(t, level, color);
        boxes.Add(t.Id, b);
        b.Title = editingId == t.Id ? draft : t.Title;
        if (b.Title.Length == 0) b.Title = editingId == t.Id ? " " : "未命名主题";
        b.Labels = string.Join("  ·  ", t.Labels);
        float maxWidth = level == 0 ? 330 : 245;
        var font = Face(level);
        var text = g.MeasureString(b.Title, font, new SizeF(maxWidth, 1_000_000), centered);
        b.TitleHeight = (float)Math.Ceiling(text.Height) + 2;
        var labels = b.Labels == "" ? SizeF.Empty : g.MeasureString(b.Labels, smallFont, new SizeF(maxWidth, 1_000_000), centered);
        b.Width = Math.Max(level == 0 ? 144 : 78, (float)Math.Ceiling(Math.Max(text.Width, labels.Width)) + 28);
        b.Height = Math.Max(level == 0 ? 55 : 34, b.TitleHeight + (labels.IsEmpty ? 0 : labels.Height + 3) + 15);
        b.TextSize = new(b.Width,b.Height);
        if (t.Image is { } image)
        {
            var size = imageDrag is { } drag && drag.Id == t.Id ? drag.Size : new SizeF(Math.Clamp(image.Width,1,100_000),Math.Clamp(image.Height,1,100_000));
            b.Image = (image.Path,size.Width,size.Height);
            b.Width = Math.Max(b.Width,b.Image.Value.Width+22);
            b.Height += b.Image.Value.Height+6;
        }
        var children = t.AllChildren().Where(row => level != 0 || row.Group != "detached").ToList();
        if (t.Folded) b.Hidden = children.Count;
        else
            for (int i = 0; i < children.Count; i++)
            {
                var child = Measure(g, children[i].Child, level + 1, level == 0 ? i % Branch.Length : color);
                child.Group = children[i].Group;
                child.Parent = b;
                b.Children.Add(child);
            }
        ReserveBoundarySpace(b);
        b.Span = Math.Max(b.Height, Span(b.Children));
        return b;
    }

    static float Span(List<Box> children) => children.Sum(c => c.Before+c.Span+c.After) + Math.Max(0, children.Count - 1) * 15;
    void Place(Box parent, List<Box> children, int side)
    {
        float top = MidY(parent) - Span(children) / 2;
        foreach (var child in children)
        {
            top += child.Before;
            float x = side > 0 ? parent.Bounds.Right + 64 : parent.Bounds.Left - 64 - child.Width;
            child.Side = side;
            child.Bounds = new RectangleF(x, top + (child.Span - child.Height) / 2, child.Width, child.Height);
            lines.Add((parent, child));
            Place(child, child.Children, side);
            top += child.Span + child.After + 15;
        }
    }

    void LayoutIfNeeded(Graphics g)
    {
        if (!invalidScene || sheet is null) return;
        boxes.Clear(); lines.Clear(); floatingRoots.Clear();
        root = Measure(g, sheet.Root, 0, 0);
        root.Bounds = new(-root.Width / 2, -root.Height / 2, root.Width, root.Height);
        int right = root.Topic.Layout switch {
            "org.xmind.ui.logic.left" => 0, "org.xmind.ui.logic.right" => root.Children.Count,
            _ => root.Topic.RightCount(root.Children.Count) };
        Place(root, root.Children.GetRange(0, right), 1);
        var left = root.Children.GetRange(right, root.Children.Count - right);
        if (root.Topic.BalancedLayout) left.Reverse();
        Place(root, left, -1);
        var detached = sheet.Root.Children("detached");
        if (detached.Count != 0)
        {
            var area = boxes.Values.Select(b => b.Bounds).Aggregate(RectangleF.Union);
            foreach (var topic in detached)
            {
                var b = Measure(g, topic, 1, boxes.Count % Branch.Length);
                b.Group = "detached";
                floatingRoots.Add(b);
                var position = topic.Position ?? new PointF(area.Left + (area.Width - b.Width) / 2,
                                                            area.Bottom + 70 + (b.Span - b.Height) / 2);
                b.Bounds = new(position, new SizeF(b.Width, b.Height));
                Place(b, b.Children, 1);
                area = RectangleF.Union(area, SubtreeBounds(b));
            }
        }
        BuildAnnotations(g);
        invalidScene = false;
    }

    static GraphicsPath Rounded(RectangleF r, float radius)
    {
        float d = Math.Min(2 * radius, Math.Min(r.Width, r.Height));
        GraphicsPath path = new();
        path.AddArc(r.X, r.Y, d, d, 180, 90); path.AddArc(r.Right-d, r.Y, d, d, 270, 90);
        path.AddArc(r.Right-d, r.Bottom-d, d, d, 0, 90); path.AddArc(r.X, r.Bottom-d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }
    static Color Tint(Color c, float mix) => Color.FromArgb((int)(255 + (c.R-255)*mix), (int)(255 + (c.G-255)*mix), (int)(255 + (c.B-255)*mix));

    void ClearPictures()
    {
        foreach (var picture in pictures.Values) picture?.Dispose();
        pictures.Clear(); pictureOrder.Clear(); cachedPixels=0;
    }
    Bitmap? Picture(string path)
    {
        if (pictures.TryGetValue(path, out var cached)) return cached;
        Bitmap? preview = null;
        try
        {
            if (document?.ReadAsset(path, MapDocument.ImageLimit) is { } data)
            {
                using var stream = new MemoryStream(data, false);
                using var image = Image.FromStream(stream);
                if ((long)image.Width * image.Height <= 50_000_000)
                {
                    EditorWindow.OrientImage(image);
                    float scale = Math.Min(1, 1536f / Math.Max(image.Width,image.Height));
                    preview = new Bitmap(image,Math.Max(1,(int)(image.Width*scale)),Math.Max(1,(int)(image.Height*scale)));
                }
            }
        }
        catch (Exception e) when (e is IOException or ArgumentException or UnauthorizedAccessException or OutOfMemoryException or System.Runtime.InteropServices.ExternalException) { }
        long pixels=preview is null?0:(long)preview.Width*preview.Height;
        while (pictureOrder.Count>0 && (pictureOrder.Count>=24 || cachedPixels+pixels>6_000_000))
        {
            string oldest=pictureOrder.Dequeue();
            if (pictures.Remove(oldest,out var old) && old is not null) { cachedPixels-=(long)old.Width*old.Height; old.Dispose(); }
        }
        cachedPixels+=pixels;
        pictures[path] = preview; pictureOrder.Enqueue(path);
        return preview;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        var g = e.Graphics;
        LayoutIfNeeded(g);
        if (root is null) return;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
        var center = Center;
        g.TranslateTransform(center.X, center.Y); g.ScaleTransform(ScaleFactor, ScaleFactor);
        var view = new RectangleF(World(e.ClipRectangle.Location), new SizeF(e.ClipRectangle.Width / ScaleFactor, e.ClipRectangle.Height / ScaleFactor));
        DrawBoundaries(g,view);
        foreach (var (p, c) in lines)
        {
            if (pointerTraveled && topicDrag?.Box == c) continue;
            if (!RectangleF.Union(p.Bounds,c.Bounds).IntersectsWith(view)) continue;
            float start = c.Side > 0 ? p.Bounds.Right : p.Bounds.Left, end = c.Side > 0 ? c.Bounds.Left : c.Bounds.Right, mid = (start+end)/2;
            using var pen = new Pen(Branch[c.Color], p.Level == 0 ? 2.1f : 1.5f);
            g.DrawBezier(pen, start, MidY(p), mid, MidY(p), mid, MidY(c), end, MidY(c));
        }
        var moving = pointerTraveled ? topicDrag?.Members : null;
        IEnumerable<Box> drawOrder = moving is null ? boxes.Values :
            boxes.Values.Where(b => !moving.Contains(b)).Concat(boxes.Values.Where(moving.Contains));
        DrawDropConnection(g);
        foreach (var b in drawOrder)
        {
            var fr = RectangleF.Inflate(b.Bounds, 32, 4);
            if (!fr.IntersectsWith(view)) continue;
            var accent = Branch[b.Color];
            var background = b.Level == 0 ? Color.FromArgb(35,73,59) : b.Level == 1 ? Tint(accent,.17f) : Color.White;
            using var fill = new SolidBrush(topicDrag?.Destination != null && moving?.Contains(b) == true ? Color.FromArgb(145, background) : background);
            using var border = new Pen(b.Level == 0 ? fill.Color : Tint(accent,.62f), 1);
            using var path = Rounded(b.Bounds, b.Level == 0 ? 13 : 8);
            g.FillPath(fill,path); g.DrawPath(border,path);
            if (objectId is null && imageId is null && !(topicDrag?.Destination != null && moving?.Contains(b) == true) &&
                (b.Topic.Id == selected || extraTopics.Contains(b.Topic.Id)))
            {
                using var selection = new Pen(Green, 1.6f);
                using var outline = Rounded(RectangleF.Inflate(b.Bounds, 3, 3), 10);
                g.DrawPath(selection, outline);
            }
            using var ink = new SolidBrush(b.Level == 0 ? Color.White : Ink);
            float contentTop = b.Bounds.Top;
            if (b.Image is { } image)
            {
                var area = new RectangleF(MidX(b)-image.Width/2,contentTop+7,image.Width,image.Height);
                if (Picture(image.Path) is { } picture)
                {
                    float scale = Math.Min(area.Width/picture.Width,area.Height/picture.Height);
                    float w = picture.Width*scale, h = picture.Height*scale;
                    g.DrawImage(picture,area.X+(area.Width-w)/2,area.Y+(area.Height-h)/2,w,h);
                }
                else g.DrawString("图片", smallFont, ink, area, centered);
                if (imageId==b.Topic.Id) DrawImageHandles(g,area);
                contentTop += image.Height+6;
            }
            float textY = b.Labels.Length == 0 ? (contentTop+b.Bounds.Bottom-b.TitleHeight)/2 : contentTop+7;
            if (editingId != b.Topic.Id)
                g.DrawString(b.Title, Face(b.Level), ink, new RectangleF(b.Bounds.Left+9, textY, b.Width-18, b.TitleHeight), centered);
            if (b.Labels.Length != 0)
                g.DrawString(b.Labels, smallFont, ink, new RectangleF(b.Bounds.Left+8, textY+b.TitleHeight, b.Width-16, b.Bounds.Bottom-textY-b.TitleHeight-3), centered);
        }
        DrawRelations(g,view);
        using var badgeText = new SolidBrush(Ink);
        foreach (var b in boxes.Values)
        {
            if (b.Hidden == 0 && b.Id != hoverFold) continue;
            var badge = Badge(b);
            if (!badge.IntersectsWith(view)) continue;
            using var fill = new SolidBrush(Paper);
            using var border = new Pen(Branch[b.Color]);
            g.FillEllipse(fill, badge);
            g.DrawEllipse(border, badge);
            if (b.Hidden > 0) g.DrawString(b.Hidden.ToString(), smallFont, badgeText, badge, centered);
            else g.DrawLine(border, badge.Left + 5, badge.Top + badge.Height/2, badge.Right - 5, badge.Top + badge.Height/2);
        }
        DrawInsertionSlot(g);
    }

    static RectangleF Badge(Box b)
    {
        float h = b.Hidden > 0 ? 20 : 15;
        float w = b.Hidden > 0 ? Math.Max(20, b.Hidden.ToString().Length*8+8) : h;
        return new(b.Side > 0 ? b.Bounds.Right+3 : b.Bounds.Left-3-w, MidY(b)-h/2, w, h);
    }
    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        var prior = previousClick;
        previousClick = null;
        Focus(); FinishTitle(true);
        using (var g=CreateGraphics()) LayoutIfNeeded(g);
        if (e.Button is MouseButtons.Right or MouseButtons.Middle)
        { panDown = true; Capture = true; dragged = false; pressAt = last = e.Location; return; }
        if (e.Button != MouseButtons.Left) return;
        pressAt = e.Location;
        pointerTraveled = false;
        if (e.Clicks > 1 && prior == ClickTarget.Fold) { previousClick = prior; return; }
        var p = World(e.Location);
        var box = BoxAt(p);
        bool plain = ModifierKeys == Keys.None;
        if (relationFrom is null && plain && FoldAt(p, box) is { } fold)
        {
            previousClick = ClickTarget.Fold;
            if (e.Clicks == 1) { pressedFold = fold.Topic.Id; Capture = true; }
            return;
        }
        if (PressObject(e,p)) return;
        if (box is not null)
        {
            bool linking = relationFrom is not null;
            PickTopic(box,e);
            if (!linking && plain && e.Clicks == 2 && imageId is null) BeginRename();
            else if (!linking && plain && e.Clicks == 1 && box.Level > 0 && box.Group is "attached" or "detached")
            {
                topicDrag = new(box, new PointF(p.X - box.Bounds.X, p.Y - box.Bounds.Y));
                ShowFold(null);
                Capture = true;
            }
            return;
        }
        if (PressBackground(e,p) && plain)
        {
            blankPressed = true;
            createOnRelease = e.Clicks == 2 && prior == ClickTarget.Blank;
            Capture = true;
        }
    }
    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (pressedFold is not null || blankPressed || topicDrag is not null)
        {
            TrackTravel(e.Location);
            MoveDraggedTopic(e.Location);
            return;
        }
        if (MoveObject(e.Location)) return;
        if (!panDown)
        {
            if (e.Button != MouseButtons.None || editor is not null || objectEditor is not null || ModifierKeys != Keys.None ||
                extraTopics.Any(id => id != selected) || CanSelectOnHover?.Invoke() == false) return;
            if (invalidScene) { using var g = CreateGraphics(); LayoutIfNeeded(g); }
            var point = World(e.Location);
            if (ActiveCurveHandle(point) is not null || ImageHandle(point) is not null) return;
            var box = BoxAt(point);
            var fold = FoldAt(point, box);
            ShowFold(fold?.Topic.Id ?? (box is { Children.Count: > 0 } ? box.Topic.Id : null));
            if (fold is null && box is not null && (box.Topic.Id != selected || objectId is not null))
            {
                imageId = null; objectId = null; extraTopics.Clear();
                Hovered?.Invoke(box.Topic.Id);
            }
            return;
        }
        dragged |= Math.Abs(e.X-pressAt.X)+Math.Abs(e.Y-pressAt.Y)>4;
        if (!dragged) return;
        pan.X += e.X-last.X; pan.Y += e.Y-last.Y;
        last = e.Location; Cursor = Cursors.Hand; Invalidate();
    }
    protected override void OnMouseUp(MouseEventArgs e)
    {
        base.OnMouseUp(e);
        if (e.Button == MouseButtons.Left && (pressedFold is not null || blankPressed || topicDrag is not null))
        {
            TrackTravel(e.Location);
            MoveDraggedTopic(e.Location);
            var fold = pressedFold;
            var drag = topicDrag;
            bool click = !pointerTraveled && ClientRectangle.Contains(e.Location);
            bool create = blankPressed && click && createOnRelease;
            if (blankPressed && click && !createOnRelease && e.Clicks == 1) previousClick = ClickTarget.Blank;
            topicDrag = null; pressedFold = null; blankPressed = false;
            Capture = false;
            if (fold is not null && click) FoldRequested?.Invoke(fold);
            else if (create) CreateFloating?.Invoke(World(e.Location));
            else if (drag is not null && pointerTraveled)
            {
                if (!ClientRectangle.Contains(e.Location) || (drag.Destination is null && drag.OverOriginal) ||
                    MoveRequested?.Invoke(drag.Box.Id, drag.Destination, drag.Box.Bounds.Location) != true)
                { invalidScene = true; Invalidate(); }
            }
            return;
        }
        if (e.Button==MouseButtons.Left && ReleaseObject()) return;
        if (!panDown) return;
        panDown = false; Capture = false; Cursor = Cursors.Default;
        if (!dragged && e.Button==MouseButtons.Right) ShowCanvasMenu(e);
    }

    void TrackTravel(Point point)
    {
        float threshold = (pressedFold != null ? 8 : topicDrag != null ? 2 : 4) * DeviceDpi / 96f;
        int dx = point.X - pressAt.X, dy = point.Y - pressAt.Y;
        pointerTraveled |= (double)dx * dx + (double)dy * dy > threshold * threshold;
    }

    protected override void OnMouseLeave(EventArgs e)
    {
        base.OnMouseLeave(e);
        ShowFold(null);
    }
    protected override void OnMouseWheel(MouseEventArgs e)
    {
        base.OnMouseWheel(e);
        FinishTitle(true);
        if ((ModifierKeys & Keys.Control) != 0) { ChangeZoom(MathF.Pow(1.12f, e.Delta / 120f), e.Location); return; }
        var distance = e.Delta / 120f * 60 * DeviceDpi / 96;
        if ((ModifierKeys & Keys.Shift) != 0) pan.X += distance;
        else pan.Y += distance;
        Invalidate();
    }
    public void ChangeZoom(float factor, Point? anchored = null)
    {
        FinishTitle(true);
        Point anchor = anchored ?? new Point(Width/2, Height/2);
        var world = World(anchor);
        zoom = Math.Clamp(zoom * factor, .08f, 4);
        pan = new(anchor.X-Width/2f-world.X*ScaleFactor, anchor.Y-Height/2f-world.Y*ScaleFactor);
        ZoomChanged?.Invoke(); Invalidate();
    }
    public void Fit()
    {
        FinishTitle(true);
        if (!IsHandleCreated) return;
        using var g = CreateGraphics();
        LayoutIfNeeded(g);
        if (boxes.Count == 0) return;
        RectangleF all = boxes.Values.Select(b => b.Bounds).Concat(AnnotationBounds()).Aggregate(RectangleF.Union);
        zoom = Math.Clamp(Math.Min((Width-64)/Math.Max(1,all.Width),(Height-64)/Math.Max(1,all.Height))*96f/DeviceDpi,.08f,1f);
        pan = new(-(all.X+all.Width/2)*ScaleFactor, -(all.Y+all.Height/2)*ScaleFactor);
        ZoomChanged?.Invoke(); Invalidate();
    }

    public void BeginRename()
    {
        if (objectId is not null) { RenameObject(); return; }
        if (editor is not null || !IsHandleCreated) return;
        using var g = CreateGraphics();
        LayoutIfNeeded(g);
        if (!boxes.TryGetValue(selected, out var b)) return;
        var onScreen = ScreenPoint(new(MidX(b),MidY(b)));
        if (!ClientRectangle.Contains(Point.Round(onScreen))) SelectTopic(selected,true);
        editingId = selected; draft = b.Topic.Title;
        var input = new InlineTitle { Multiline = true, WordWrap = true, BorderStyle = BorderStyle.FixedSingle,
            TextAlign = HorizontalAlignment.Center, Text = draft, AcceptsReturn = true, AccessibleName = "主题名称" };
        editor = input;
        input.Font = new Font(Face(b.Level).FontFamily, Math.Max(9,Face(b.Level).Size*ScaleFactor), Face(b.Level).Style, GraphicsUnit.Pixel);
        Controls.Add(input);
        PositionEditor();
        input.TextChanged += (_,_) => { draft = input.Text.Replace("\r\n","\n"); invalidScene = true; PositionEditor(); Invalidate(); };
        input.KeyDown += (_,e) => {
            if (input.Composing) return;
            if (e.KeyCode == Keys.Escape || (e.KeyCode == Keys.Enter && !e.Shift))
            { e.SuppressKeyPress = true; FinishTitle(e.KeyCode != Keys.Escape); Focus(); }
        };
        input.LostFocus += (_,_) => FinishTitle(true);
        input.SelectAll(); input.Focus();
    }

    void PositionEditor()
    {
        if (editor is null || editingId is null) return;
        using var g = CreateGraphics();
        LayoutIfNeeded(g);
        if (!boxes.TryGetValue(editingId,out var b)) return;
        float imageOffset = b.Image is { } image ? image.Height+6 : 0;
        var tl = ScreenPoint(new PointF(b.Bounds.Left+4,b.Bounds.Top+3+imageOffset));
        editor.Bounds = new((int)tl.X,(int)tl.Y,Math.Max(32,(int)((b.Width-8)*ScaleFactor)),
            Math.Max(editor.Font.Height+6,(int)((b.Height-6-imageOffset)*ScaleFactor)));
    }

    public void FinishTitle(bool commit)
    {
        FinishObjectTitle(commit);
        if (editor is null || editingId is null) return;
        var input = editor; var id = editingId; var value = draft;
        editor = null; editingId = null; invalidScene = true;
        Controls.Remove(input); input.Font.Dispose(); input.Dispose();
        if (commit) Renamed?.Invoke(id, value);
        Invalidate();
    }
    protected override void Dispose(bool disposing)
    {
        if (disposing) { ClearPictures(); rootFont.Dispose(); branchFont.Dispose(); leafFont.Dispose(); smallFont.Dispose(); centered.Dispose(); }
        base.Dispose(disposing);
    }
}
