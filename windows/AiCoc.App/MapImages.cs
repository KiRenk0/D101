using System.Globalization;
using System.Windows.Media.Imaging;

namespace AiCoc.App;

/// <summary>底图的切片、拼合与坐标网格。</summary>
internal static class MapImages
{
    private static BitmapSource Load(byte[] data)
    {
        try
        {
            return Ui.Image(data);
        }
        catch (Exception e) when (e is NotSupportedException or IOException or ArgumentException)
        {
            throw new CocException("无法读取这张图片");
        }
    }

    public static (int Width, int Height) SizeOf(byte[] data) => Load(data) is var b ? (b.PixelWidth, b.PixelHeight) : default;

    private static byte[] Jpeg(BitmapSource b, int quality)
    {
        var enc = new JpegBitmapEncoder { QualityLevel = quality };
        enc.Frames.Add(BitmapFrame.Create(b));
        using var ms = new MemoryStream();
        enc.Save(ms);
        return ms.ToArray();
    }

    private static RenderTargetBitmap Draw(int width, int height, Action<DrawingContext> draw)
    {
        var v = new DrawingVisual();
        RenderOptions.SetBitmapScalingMode(v, BitmapScalingMode.HighQuality);
        using (var dc = v.RenderOpen()) draw(dc);
        var bmp = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
        bmp.Render(v);
        bmp.Freeze();
        return bmp;
    }

    /// <summary>底图编码后的总长度上限。太大时存档和联机都会变慢</summary>
    private const int MaxTotal = 2_000_000;

    /// <summary>按格切成小图，总量超过上限时缩小每格的图。各小图开头相同的部分（JPEG 的表）只存一次，否则比图像本身还大。</summary>
    public static (string Head, Dictionary<string, string> Tiles) Cut(byte[] data, int columns, int rows)
    {
        var src = Load(data);
        for (var side = Math.Clamp(src.PixelWidth / columns, 16, 48); ; side = side * 3 / 4)
        {
            var made = Cut(src, columns, rows, side);
            if (side <= 12 || made.Tiles.Values.Sum(t => t.Length) <= MaxTotal) return made;
        }
    }

    private static (string Head, Dictionary<string, string> Tiles) Cut(BitmapSource src, int columns, int rows, int side)
    {
        var whole = Draw(side * columns, side * rows, dc => dc.DrawImage(src, new(0, 0, side * columns, side * rows)));
        var all = new Dictionary<string, byte[]>();
        for (var y = 0; y < rows; y++)
            for (var x = 0; x < columns; x++)
                all[new Cell(x, y).ToString()] = Jpeg(new CroppedBitmap(whole, new(x * side, y * side, side, side)), 75);
        var first = all.Values.First();
        var same = all.Values.Min(t =>
        {
            var i = 0;
            while (i < t.Length && i < first.Length && t[i] == first[i]) i++;
            return i;
        });
        // 三个字节一组才能直接拼接 base64
        same = same / 3 * 3;
        return (Convert.ToBase64String(first, 0, same), all.ToDictionary(x => x.Key, x => Convert.ToBase64String(x.Value, same, x.Value.Length - same)));
    }

    public static BitmapImage? Tile(string head, string rest)
    {
        try
        {
            return Ui.Image(Convert.FromBase64String(head + rest));
        }
        catch (Exception e) when (e is FormatException or NotSupportedException or IOException or ArgumentException)
        {
            return null;
        }
    }

    /// <summary>在图上叠加坐标网格，供模型读图。长边不超过 1568 像素。</summary>
    public static string WithGrid(ImageSource image, int columns, int rows)
    {
        var side = Math.Clamp(1520 / Math.Max(columns, rows), 24, 80);
        const int edge = 24;
        var bmp = Draw(edge + side * columns, edge + side * rows, dc =>
        {
            dc.DrawRectangle(Brushes.White, null, new(0, 0, edge + side * columns, edge + side * rows));
            dc.DrawImage(image, new(edge, edge, side * columns, side * rows));
            var pen = new Pen(new SolidColorBrush(Color.FromArgb(150, 255, 0, 80)), 1);
            for (var x = 0; x <= columns; x++) dc.DrawLine(pen, new(edge + x * side, 0), new(edge + x * side, edge + rows * side));
            for (var y = 0; y <= rows; y++) dc.DrawLine(pen, new(0, edge + y * side), new(edge + columns * side, edge + y * side));
            void Label(string t, double cx, double cy)
            {
                var f = Text(t, 13, Brushes.Black);
                dc.DrawText(f, new(cx - f.Width / 2, cy - f.Height / 2));
            }
            for (var x = 0; x < columns; x++) Label(new Cell(x, 0).ToString()[..^1], edge + (x + 0.5) * side, edge / 2);
            for (var y = 0; y < rows; y++) Label((y + 1).ToString(), edge / 2, edge + (y + 0.5) * side);
        });
        return $"data:image/jpeg;base64,{Convert.ToBase64String(Jpeg(bmp, 85))}";
    }

    public static string WithGrid(byte[] data, int columns, int rows) => WithGrid(Load(data), columns, rows);

    /// <summary>把小图拼回整张，没有的格子留白。</summary>
    public static ImageSource Compose(MapState s)
    {
        const int side = 48;
        return Draw(side * s.Map.Width, side * s.Map.Height, dc =>
        {
            foreach (var (key, rest) in s.Tiles)
                if (Tile(s.TileHead, rest) is { } t && Cell.Parse(key) is var c) dc.DrawImage(t, new(c.X * side, c.Y * side, side, side));
        });
    }

    public static string? Picture(MapState s) => s.Tiles.Count == 0 ? null : WithGrid(Compose(s), s.Map.Width, s.Map.Height);

    private static readonly Typeface RegularFace = new(new FontFamily("Microsoft YaHei UI"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
    private static readonly Typeface BoldFace = new(new FontFamily("Microsoft YaHei UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);

    public static FormattedText Text(string s, double size, Brush brush, bool bold = false) =>
        new(s, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, bold ? BoldFace : RegularFace, size, brush, 1);
}
