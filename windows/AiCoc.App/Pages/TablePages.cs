using AiCoc.Core.Import;

namespace AiCoc.App.Pages;

/// <summary>编辑一张随机表或牌堆。</summary>
public sealed class RandomTablePage : PageView
{
    private readonly RandomTable? _old;
    private string _title, _text;
    private bool _deck, _saved;

    public RandomTablePage(RandomTable? old, bool deck = false, string title = "", string text = "")
    {
        _old = old;
        (_title, _deck, _text) = old is null ? (title, deck, text) : (old.Title, old.Deck, old.ToText());
    }

    public override string Title => _old is null ? "新建随机表" : _old.Title;
    public override string Section => "library";
    public override IEnumerable<UIElement> Actions =>
    [
        _old is null ? Ui.Muted("") : Ui.Btn("删除", async () =>
        {
            if (!await Shell.Confirm($"删除“{_old.Title}”？", "已经抽出的结果还留在记录里。", "删除", true)) return;
            S.Store.DeleteTable(_old.Id);
            _saved = true;
            await Shell.Back();
        }, icon: Icon.Delete24),
        Ui.Btn("保存", Save, Look.Primary, Icon.Save24),
    ];

    private bool Dirty => _old is null ? _text.Trim().Length > 0 : (_title, _deck, _text) != (_old.Title, _old.Deck, _old.ToText());
    public override async Task<bool> CanLeave() => _saved || !Dirty || await Shell.Confirm("放弃未保存的修改？", ok: "放弃", danger: true);

    private async Task Save()
    {
        if (_title.Trim().Length is 0 or > 60) throw new CocException("请填写名称（1–60 字）");
        S.Store.Save(RandomTable.Parse(_text, _deck, _old?.Id ?? Guid.NewGuid().ToString(), _title.Trim()) with { CreatedAt = _old?.CreatedAt ?? Core.Data.Store.Now });
        _saved = true;
        Shell.Toast("已保存");
        await Shell.Back();
    }

    public override void Refresh()
    {
        var text = Ui.Input(_text, v => _text = v, _deck ? "红桃A\n小王×2" : "1-3：雨\n4-5：阴\n6：晴", 0, true).Name("随机表内容");
        (text.MinHeight, text.MaxHeight) = (260, 620);
        Content = Ui.Col(16,
        Ui.Panel(null, null, Ui.Fields(Ui.Field("名称", Ui.Input(_title, v => _title = v, "玩家和 AI 主持都能看到", 60).Name("随机表名称")),
            Ui.Field("类型", Ui.Segments([new("0", "随机表"), new("1", "牌堆")], _deck ? "1" : "0", v =>
            {
                _deck = v == "1";
                Refresh();
            }), _deck ? "抽出的牌不放回，抽完自动重洗" : "每次都重新掷骰，结果可以重复"))),
        Ui.Panel("内容", null,
            Ui.Muted(_deck ? "每行一张牌。同一种有几张时，在行尾写“×3”。" : "每行一条，会自动编号并决定用什么骰子。要指定范围就写“1-3：雨”；不是单个骰子时，第一行写“骰子：2D6”。行尾写“×3”表示占三份。"),
            text));
    }

    /// <summary>读 txt 或 csv。一眼看得出是牌堆的由用户在编辑页里切换。</summary>
    public static RandomTablePage Open(string file)
    {
        var data = File.ReadAllBytes(file);
        if (data.Length > 2 * 1024 * 1024) throw new CocException("文件太大");
        return new(null, false, Path.GetFileNameWithoutExtension(file) is var n && n.Length > 60 ? n[..60] : n, Documents.Decode(data).ReplaceLineEndings("\n").Trim());
    }
}
