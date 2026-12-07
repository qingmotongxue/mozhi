using System.Drawing.Imaging;
using Mozhi.Core;
using Wic=System.Windows.Media.Imaging;

namespace Mozhi.Windows;

internal sealed partial class EditorWindow
{
    void AddInsertItems(ContextMenuStrip menu)
    {
        menu.Items.Add("外框",null,(_,_)=>{ if (CommitInputs()) canvas.AddBoundary(); });
        menu.Items.Add("关联线",null,(_,_)=>{ if (CommitInputs()) canvas.AddRelationship(); });
        menu.Items.Add("图片…",null,(_,_)=>ChooseImage());
    }

    void BuildInsertTools(FlowLayoutPanel tools)
    {
        var insert=ButtonFor("插入 ▾",()=>{});
        var choices=new ContextMenuStrip(); AddInsertItems(choices);
        choices.Items.Add("富文本笔记",null,(_,_)=>ShowInspector(true));
        insert.Click+=(_,_)=>choices.Show(insert,new Point(0,insert.Height));
        insert.Disposed+=(_,_)=>choices.Dispose(); tools.Controls.Add(insert);
        canvas.Edit+=action=>CommitInputs() && Change(action);
        canvas.Feedback+=Notice;
        var menu=new ContextMenuStrip(); AddInsertItems(menu);
        menu.Items.Add("编辑名称",null,(_,_)=>canvas.BeginRename());
        menu.Items.Add("富文本笔记",null,(_,_)=>ShowInspector(true));
        menu.Items.Add("删除选中项",null,(_,_)=>{ if (!canvas.DeleteObject()) Delete(); });
        canvas.MenuRequested+=p=>menu.Show(canvas,p);
        canvas.Disposed+=(_,_)=>menu.Dispose();
        canvas.AllowDrop=true;
        canvas.DragEnter+=(_,e)=>{ e.Effect=e.Data?.GetDataPresent(DataFormats.FileDrop)==true?DragDropEffects.Copy:DragDropEffects.None; };
        canvas.DragDrop+=(_,e)=>{
            if (e.Data?.GetData(DataFormats.FileDrop) is not string[] { Length: 1 } paths) return;
            if (!CommitInputs()) return;
            if (canvas.TopicAt(canvas.PointToClient(new(e.X,e.Y))) is { } id) SelectTopic(id,false);
            LoadPicture(paths[0]);
        };
    }

    void ChooseImage()
    {
        if (!CommitInputs()) return;
        using var dialog=new OpenFileDialog { Filter="图片|*.png;*.jpg;*.jpeg;*.gif;*.bmp;*.tif;*.tiff|所有文件|*.*",CheckFileExists=true };
        if (dialog.ShowDialog(this)==DialogResult.OK) LoadPicture(dialog.FileName);
    }
    static byte[] Png(Image image)
    {
        using var bitmap=new Bitmap(image);
        using var stream=new MemoryStream();
        bitmap.Save(stream,ImageFormat.Png);
        if (stream.Length>MapDocument.ImageLimit) throw new InvalidDataException("转换后的图片超过 24 MB。");
        return stream.ToArray();
    }
    static void CheckPixels(int width,int height)
    {
        if (width<=0 || height<=0 || (long)width*height>50_000_000) throw new InvalidDataException("图片尺寸过大或无效。");
    }
    void LoadPicture(string path)
    {
        try
        {
            using var file=File.OpenRead(path);
            if (file.Length is <=0 or >MapDocument.ImageLimit) throw new InvalidDataException("请选择 24 MB 以内的图片。");
            using var data=new MemoryStream((int)file.Length); file.CopyTo(data); data.Position=0;
            var decoder=Wic.BitmapDecoder.Create(data,Wic.BitmapCreateOptions.DelayCreation,Wic.BitmapCacheOption.OnDemand);
            var frame=decoder.Frames[0]; CheckPixels(frame.PixelWidth,frame.PixelHeight);
            data.Position=0;
            using var img=Image.FromStream(data);
            var mime=img.RawFormat.Guid==ImageFormat.Jpeg.Guid?"image/jpeg":img.RawFormat.Guid==ImageFormat.Gif.Guid?"image/gif":"image/png";
            bool native=img.RawFormat.Guid==ImageFormat.Png.Guid || mime!="image/png";
            bool oriented=OrientImage(img);
            if (oriented || !native) InsertImage(Png(img),"image/png",img.Width,img.Height);
            else InsertImage(data.ToArray(),mime,img.Width,img.Height);
        }
        catch(Exception e) { Error(e); }
    }
    internal static bool OrientImage(Image image)
    {
        const int orientation=0x112;
        if (!image.PropertyIdList.Contains(orientation) || image.GetPropertyItem(orientation)?.Value is not { Length: >=2 } bytes) return false;
        var turn=BitConverter.ToUInt16(bytes) switch { 2=>RotateFlipType.RotateNoneFlipX,3=>RotateFlipType.Rotate180FlipNone,4=>RotateFlipType.Rotate180FlipX,
            5=>RotateFlipType.Rotate90FlipX,6=>RotateFlipType.Rotate90FlipNone,7=>RotateFlipType.Rotate270FlipX,8=>RotateFlipType.Rotate270FlipNone,_=>RotateFlipType.RotateNoneFlipNone };
        if (turn==RotateFlipType.RotateNoneFlipNone) return false;
        image.RotateFlip(turn); return true;
    }
    bool PasteImage()
    {
        try
        {
            if (Clipboard.ContainsImage() && Clipboard.GetImage() is { } image)
            {
                using (image)
                {
                    if (!CommitInputs()) return true;
                    CheckPixels(image.Width,image.Height); InsertImage(Png(image),"image/png",image.Width,image.Height);
                }
                return true;
            }
            if (Clipboard.ContainsFileDropList() && Clipboard.GetFileDropList() is { Count: 1 } files && files[0] is { } path)
            { if (CommitInputs()) LoadPicture(path); return true; }
            return false;
        }
        catch(Exception e) { Error(e); return true; }
    }
    void InsertImage(byte[] bytes,string mime,int width,int height)
    {
        var topic=ActiveTopic;
        if (Change(()=>doc.ImportImage(topic,bytes,mime,width,height))) { canvas.SelectImage(topic.Id); Notice("拖动图片四角可等比缩放"); }
    }
}
