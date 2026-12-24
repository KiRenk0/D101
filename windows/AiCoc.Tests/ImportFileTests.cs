using System.Buffers.Binary;
using System.IO.Compression;
using System.Text;
using AiCoc.Core;
using AiCoc.Core.Import;
using Xunit;

namespace AiCoc.Tests;

/// <summary>标准用例只覆盖识别逻辑，这里测真实文件格式的读取。</summary>
public class ImportFileTests
{
    private static byte[] Zip(params (string Path, string Text)[] files)
    {
        using var ms = new MemoryStream();
        using (var zip = new ZipArchive(ms, ZipArchiveMode.Create, true))
            foreach (var (path, text) in files)
            {
                using var w = new StreamWriter(zip.CreateEntry(path).Open());
                w.Write(text);
            }
        return ms.ToArray();
    }

    private static byte[] Xlsx(string sheet, string strings) => Zip(
        ("xl/workbook.xml", """<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="人物卡" sheetId="1" r:id="rId7"/></sheets></workbook>"""),
        ("xl/_rels/workbook.xml.rels", """<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId7" Type="t" Target="worksheets/sheet1.xml"/></Relationships>"""),
        ("xl/sharedStrings.xml", $"""<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">{strings}</sst>"""),
        ("xl/worksheets/sheet1.xml", $"""<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">{sheet}</worksheet>"""));

    [Fact]
    public void ReadsXlsxCells()
    {
        var sheets = XlsxCard.Read(Xlsx(
            """
            <sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1"><f>SUM(1,2)</f><v>50</v></c><c r="D1" t="inlineStr"><is><t>65</t></is></c></row>
            <row r="3"><c r="A3" t="e"><v>#REF!</v></c><c r="B3" t="str"><f>x</f><v> 侦探 </v></c><c r="AA3"><v>1.5</v></c></row></sheetData>
            <mergeCells count="1"><mergeCell ref="A1:B2"/></mergeCells>
            """,
            "<si><r><t>力</t></r><r><t>量</t></r><rPh sb=\"0\" eb=\"1\"><t>li</t></rPh></si>"));
        var rows = Assert.Single(sheets).Rows;
        Assert.Equal((3, 27), (rows.Count, rows[0].Count));
        Assert.Equal(["力量", SheetData.Merged, 50.0, 65.0], rows[0].Take(4));
        Assert.Equal([SheetData.Merged, SheetData.Merged, null], rows[1].Take(3));
        Assert.Equal([null, "侦探"], rows[2].Take(2));
        Assert.Equal(1.5, rows[2][26]);
        Assert.Equal(50, XlsxCard.Parse(sheets).Attrs[Attr.STR]);
    }

    [Fact]
    public void RejectsBrokenOfficeFiles()
    {
        Assert.Contains("无法读取", Assert.Throws<CocException>(() => XlsxCard.Read([1, 2, 3])).Message);
        Assert.Contains("无法读取", Assert.Throws<CocException>(() => XlsxCard.Read(Zip(("a.txt", "x")))).Message);
        Assert.Contains("无法读取", Assert.Throws<CocException>(() => Documents.ReadDocx([1, 2, 3])).Message);
    }

    [Fact]
    public void ReadsDocxParagraphs()
    {
        var text = Documents.ReadDocx(Zip(("word/document.xml",
            """<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:pPr><w:tabs><w:tab w:pos="1"/></w:tabs></w:pPr><w:r><w:t xml:space="preserve">力量50 </w:t></w:r><w:r><w:t>敏捷55</w:t></w:r></w:p><w:tbl><w:tr><w:tc><w:p><w:r><w:t>侦查60</w:t></w:r></w:p></w:tc></w:tr></w:tbl></w:body></w:document>""")));
        Assert.Equal("力量50 敏捷55\n\n侦查60", text);
    }

    private static byte[] Png(params (string Type, byte[] Body)[] chunks)
    {
        using var ms = new MemoryStream();
        ms.Write([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]);
        var len = new byte[4];
        foreach (var (type, body) in chunks.Append(("IEND", [])))
        {
            BinaryPrimitives.WriteInt32BigEndian(len, body.Length);
            ms.Write(len);
            ms.Write(Encoding.ASCII.GetBytes(type));
            ms.Write(body);
            ms.Write(new byte[4]);
        }
        return ms.ToArray();
    }

    [Fact]
    public void ReadsTavernPngPreferringV3()
    {
        static string B64(string name) => Convert.ToBase64String(Encoding.UTF8.GetBytes(Json.Write(new { data = new { name, description = "管理员" } })));
        var png = Png(("tEXt", Encoding.Latin1.GetBytes($"chara\0{B64("旧")}")), ("iTXt", Encoding.Latin1.GetBytes($"ccv3\0\0\0\0\0{B64("苏晚")}")));
        Assert.Equal("苏晚", Tavern.Parse(Tavern.ReadPng(png)).Draft.Name);
        Assert.Contains("没有角色卡数据", Assert.Throws<CocException>(() => Tavern.ReadPng(Png())).Message);
        // 长度字段超出文件时不能越界
        Assert.Throws<CocException>(() => Tavern.ReadPng([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, 0xff, 0xff, 0xff, 0xff, 1, 2, 3, 4, 5, 6, 7, 8]));
    }

    [Fact]
    public void DecodesChineseText()
    {
        Assert.Equal("雾港", Documents.Decode([0xce, 0xed, 0xb8, 0xdb]));
        Assert.Equal("雾港", Documents.Decode([0xef, 0xbb, 0xbf, .. Encoding.UTF8.GetBytes("雾港")]));
        Assert.Equal("雾港", Documents.Decode([0xff, 0xfe, .. Encoding.Unicode.GetBytes("雾港")]));
    }

    [Fact]
    public void EventsRoundTripAndForceKpOnly()
    {
        var e = GameLog.Stamp(4, new SummaryEvent(3, "内幕"), Seat.KpId, Visibility.Public);
        var back = Json.Read<GameEvent>(Json.Write(e));
        Assert.Equal((5, true), (back.Seq, back.Vis.IsKp));
        Assert.Empty(GameLog.Visible([back with { Vis = Visibility.Public }], "p1"));
        // type 不在最前也能读
        Assert.IsType<RetractEvent>(Json.Read<GameEvent>("""{"id":"a","seq":2,"fromSeq":1,"vis":{"seats":["p1"]},"type":"retract"}"""));
    }
}
