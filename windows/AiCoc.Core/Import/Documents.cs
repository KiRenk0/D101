using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml;
using System.Xml.Linq;

namespace AiCoc.Core.Import;

public static class Documents
{
    static Documents() => Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);

    /// <summary>解码文本文件：BOM → UTF-8 → GB18030（国内旧 txt 常见）。</summary>
    public static string Decode(byte[] b)
    {
        if (b is [0xff, 0xfe, ..]) return Encoding.Unicode.GetString(b, 2, b.Length - 2);
        if (b is [0xfe, 0xff, ..]) return Encoding.BigEndianUnicode.GetString(b, 2, b.Length - 2);
        var skip = b is [0xef, 0xbb, 0xbf, ..] ? 3 : 0;
        try
        {
            return new UTF8Encoding(false, true).GetString(b, skip, b.Length - skip);
        }
        catch (DecoderFallbackException)
        {
            return Encoding.GetEncoding("GB18030").GetString(b);
        }
    }

    public static string ReadDocx(byte[] data)
    {
        try
        {
            using var zip = new ZipArchive(new MemoryStream(data), ZipArchiveMode.Read);
            using var stream = (zip.GetEntry("word/document.xml") ?? throw new InvalidDataException()).Open();
            using var reader = XmlReader.Create(stream, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null });
            var sb = new StringBuilder();
            Walk(XDocument.Load(reader, LoadOptions.PreserveWhitespace).Root!, sb);
            return Tidy(sb.ToString());
        }
        catch (Exception e) when (e is InvalidDataException or XmlException)
        {
            throw new CocException("无法读取这个 Word 文件。请确认它是 .docx；旧版 .doc 请先另存为 .docx");
        }
    }

    private static void Walk(XElement e, StringBuilder sb)
    {
        switch (e.Name.LocalName)
        {
            case "t": sb.Append(e.Value); return;
            case "tab": sb.Append('\t'); return;
            case "br" or "cr": sb.Append('\n'); return;
            // 兼容内容与正文重复；删除的修订不算正文；属性里的 tab 是制表位定义
            case "Fallback" or "del" or "pPr" or "rPr": return;
        }
        foreach (var c in e.Elements()) Walk(c, sb);
        if (e.Name.LocalName == "p") sb.Append("\n\n");
    }

    private static readonly Regex Control = new(@"[\u0000-\u0008\u000b\u000c\u000e-\u001f]");
    private static readonly Regex LineTail = new(@"[ \t]+\n");
    private static readonly Regex ManyLines = new(@"\n{3,}");

    public static string Tidy(string s) =>
        ManyLines.Replace(LineTail.Replace(Control.Replace(s.Replace("\r\n", "\n").Replace('\r', '\n'), ""), "\n"), "\n\n").Trim();

    private static readonly Regex Ended = new(@"[。！？；：…”」』）.!?:]\z");
    private static readonly Regex NewBlock = new(@"^[\s　]|^[第【#●·\-0-9]");
    private static readonly Regex EnglishEnd = new(@"[A-Za-z,]\z");
    private static readonly Regex EnglishStart = new("^[A-Za-z]");

    /// <summary>PDF 按版面断行，把句中的硬换行接回去，保留段落和标题。</summary>
    public static string JoinPdfLines(string s)
    {
        var lines = Tidy(s).Split('\n');
        var widths = lines.Select(l => l.Length).Where(n => n > 8).Order().ToArray();
        var full = widths.Length == 0 ? 0 : widths[(int)(widths.Length * 0.7)] * 0.8;
        var sb = new StringBuilder();
        for (var i = 0; i < lines.Length; i++)
        {
            var l = lines[i];
            sb.Append(l);
            if (i == lines.Length - 1) break;
            var next = lines[i + 1];
            var wrapped = l.Length > 8 && l.Length >= full && next.Length > 0 && !Ended.IsMatch(l) && !NewBlock.IsMatch(next);
            if (!wrapped) sb.Append('\n');
            else if (EnglishEnd.IsMatch(l) && EnglishStart.IsMatch(next)) sb.Append(' ');
        }
        return sb.ToString();
    }
}
