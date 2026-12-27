using AiCoc.Core.Engine;
using AiCoc.Core.Import;

namespace AiCoc.App.Pages;

public sealed class LibraryPage : PageView
{
    private static BookRole _role = BookRole.Module;
    /// <summary>正在看随机表，它不是 Book</summary>
    private static bool _tables;

    public override string Title => "资料库";
    public override string Section => "library";
    internal static readonly Option[] Roles = [new("Module", "模组"), new("Story", "故事书"), new("Rules", "规则书")];
    internal static string RoleName(BookRole r) => Roles.First(o => o.Value == r.ToString()).Label;

    public override IEnumerable<UIElement> Actions => _tables ?
    [
        Ui.Btn("载入示例", () =>
        {
            S.Store.InstallTables();
            Refresh();
        }, icon: Icon.BookStar24),
        Ui.Btn("导入文件", () =>
        {
            if (Ui.PickFiles("选择 txt 或 csv", [".txt", ".csv"]) is [var f]) Shell.Open(RandomTablePage.Open(f));
        }, icon: Icon.ArrowImport24),
        Ui.Btn("新建", () => Shell.Open(new RandomTablePage(null)), Look.Primary, Icon.Add24),
    ] : [Ui.Btn("载入示例", () => RpgUi.Samples(Refresh), icon: Icon.BookStar24), Ui.Btn($"导入{RoleName(_role)}", Import, Look.Primary, Icon.ArrowImport24, "正在读取…")];

    internal static string Size(Book b) => b.Kind == BookKind.Lorebook ? $"{b.Entries.Count} 个词条" : $"{b.Text.Length:N0} 字";

    private async Task Import()
    {
        var role = _role;
        var files = Ui.PickFiles("选择文件", Importer.BookTypes, true);
        Book? last = null;
        try
        {
            foreach (var f in files)
            {
                last = await Task.Run(() => Importer.Book(Path.GetFileName(f), File.ReadAllBytes(f), role));
                S.Store.Save(last);
            }
        }
        finally
        {
            Refresh();
        }
        if (last is null) return;
        // 规则包可能从别的分类导入，跟着切过去
        if (last.Role != _role)
        {
            _role = last.Role;
            Refresh();
            Shell.UpdateHeader();
        }
        Shell.Toast($"已导入 {files.Length} 个文件");
        if (files.Length == 1) Shell.Open(new BookPage(last.Id));
    }

    public override void Refresh()
    {
        void Pick(string v)
        {
            _tables = v == "Tables";
            if (!_tables) _role = Enum.Parse<BookRole>(v);
            Refresh();
            Shell.UpdateHeader();
        }
        var tabs = Ui.Segments([.. Roles, new("Tables", "随机表")], _tables ? "Tables" : _role.ToString(), Pick);
        if (_tables)
        {
            var all = S.Store.Tables();
            Content = Ui.Col(14, tabs, Ui.Muted("随机表和牌堆可以放到跑团的“桌面”上，由你或 AI 主持来抽，结果由程序掷出。支持手写和导入 txt、csv。"),
                all.Count > 0 ? null : Ui.Empty("还没有随机表。可以新建，或点“载入示例”看看扑克牌和塔罗牌。"),
                Ui.List(all.Select(UIElement? (t) => Ui.Item(Ui.Col(2, Ui.Head(t.Title, 16), Ui.Muted(t.Deck ? $"牌堆 · {t.Cards} 张" : $"随机表 · {t.Dice} · {t.Rows.Count} 条")), t.Title, () => Shell.Open(new RandomTablePage(t))))));
            return;
        }
        var (about, empty) = _role switch
        {
            BookRole.Module => ("模组是一局的剧本，只给 KP 看。支持 txt、md、docx、文字版 pdf。", "还没有模组。没有模组也能开团，AI 会即兴创作。"),
            BookRole.Story => ("故事书是补充设定：世界书在提到关键词时启用，长文按相关段落检索。支持酒馆世界书 json、txt、md、docx、pdf。", "还没有故事书。"),
            _ => ("规则书告诉 AI 这一局按什么规则裁定，新开一局时选用。支持 txt、md、docx、文字版 pdf，以及规则包 json。", "还没有规则书。可以导入自己的，或点“载入示例”看看《灯火轻规则》。"),
        };
        var books = S.Store.Books().Where(b => b.Role == _role).ToList();
        Content = Ui.Col(14,
            tabs,
            Ui.Muted(about),
            books.Count > 0 ? null : Ui.Empty(empty),
            Ui.List(books.Select(UIElement? (b) => Ui.Item(Ui.Col(2, Ui.Head(b.Title, 16),
                Ui.Muted($"{(b.System is { } s ? $"{RpgSystem.ShortLabel(s)} · " : "")}{(b.Kind == BookKind.Lorebook ? "世界书" : "长文")} · {Size(b)}{(b.Index is null ? "" : " · 已建索引")}{(b.Role == BookRole.Rules ? b.Sheet is null ? " · 未整理要点" : " · 已有要点" : "")}")), b.Title, () => Shell.Open(new BookPage(b.Id))))));
    }
}

public sealed class BookPage(string id) : PageView
{
    private Book _book = null!;
    private bool _open;
    private string? _draft;
    private RuleSheet? _sheet;

    public override string Title => _book.Title;
    public override string Section => "library";
    public override IEnumerable<UIElement> Actions => [Ui.Btn("删除", async () =>
    {
        if (!await Shell.Confirm($"删除《{_book.Title}》？", ok: "删除", danger: true)) return;
        S.Store.DeleteBook(id);
        (_draft, _sheet) = (null, null);
        await Shell.Back();
    }, Look.Secondary, Icon.Delete24)];

    public override async Task<bool> CanLeave() => (_draft is null && _sheet is null) || await Shell.Confirm("放弃未保存的修改？", $"{(_draft is null ? "规则要点" : "正文")}的改动还没有保存。", "放弃", true);

    private void Save(Book b)
    {
        S.Store.Save(b);
        _book = b;
    }

    public override void Refresh()
    {
        _book = S.Store.Book(id) ?? throw new CocException("这份资料已被删除");
        var title = Ui.Input(_book.Title, _ => { }, max: 100);
        title.LostKeyboardFocus += (_, _) =>
        {
            var t = title.Text.Trim();
            if (t.Length == 0 || t == _book.Title) return;
            Save(_book with { Title = t });
            Shell.UpdateHeader();
        };
        var isText = _book.Kind == BookKind.Text;
        Content = Ui.Col(16,
            Ui.Panel(null, null, Ui.Fields(Ui.Field("标题", title), Ui.Field("用途", Ui.Select(LibraryPage.Roles, _book.Role.ToString(), v =>
            {
                Save(_book with { Role = Enum.Parse<BookRole>(v) });
                Refresh();
            })), Ui.Field("适用规则", Ui.Select(RpgUi.Options().Prepend(new("", "任意规则")), _book.System?.ToString() ?? "", v => Save(_book with { System = v.Length > 0 ? Enum.Parse<RuleSystem>(v) : null })))), Ui.Muted(LibraryPage.Size(_book))),
            _book.Role == BookRole.Module && isText ? Index() : _book.Role == BookRole.Rules ? Sheet() : null,
            Ui.Panel("内容", null, !isText ? Lore() : _book.Role == BookRole.Module && !_open ? Hidden() : Editor()));
    }

    private Flow Hidden() => Ui.Row(Ui.Btn("显示内容", () =>
    {
        _open = true;
        Refresh();
    }), Ui.Muted("会剧透。如果打算当玩家，建议不要看。"));

    // ---------- 索引 ----------

    private Border Index()
    {
        var isLong = Retrieval.EstimateTokens(_book.Text) > 20000;
        var progress = Ui.Muted("");
        progress.Visibility = Visibility.Collapsed;
        var build = Ui.Btn(_book.Index is null ? "用 AI 整理索引" : "重新整理", async () =>
        {
            progress.Visibility = Visibility.Visible;
            try
            {
                var index = await AiLibrary.IndexModule(r => S.Chat(Role.Summary, r), Retrieval.SplitChunks(_book.Text), (d, t) => progress.Text = $"已读 {d} / {t} 部分");
                Save(_book with { Index = index });
                Shell.Toast("索引已建好");
                Refresh();
            }
            finally
            {
                progress.Visibility = Visibility.Collapsed;
            }
        }, isLong && _book.Index is null ? Look.Primary : Look.Secondary, Icon.Sparkle24, "整理中…");
        UIElement? list = null;
        if (_book.Index is { } x && _open)
            list = Ui.Col(6, new[] { ("场景", x.Scenes), ("人物", x.Npcs), ("线索", x.Clues) }.Where(g => g.Item2.Count > 0)
                .SelectMany(IEnumerable<UIElement?> (g) => [Ui.Text(g.Item1, 14, true), .. g.Item2.Select(i => Ui.Text($"· {i.Name}：{i.Note}"))]));
        return Ui.Panel("场景索引", build,
            Ui.Muted(isLong ? "这个模组较长，AI 主持时不会每次读全文。建好索引后，它能更准确地找到场景、人物和线索。" : "这个模组不长，AI 主持时会直接读全文，不建索引也可以。"), progress, list);
    }

    // ---------- 规则要点 ----------

    private Border Sheet()
    {
        var x = _sheet ?? _book.Sheet ?? new();
        Flow actions = null!;
        void Set(Func<RuleSheet, RuleSheet> change)
        {
            _sheet = change(_sheet ?? x);
            actions.Visibility = Visibility.Visible;
        }
        FrameworkElement Box(string value, Func<RuleSheet, string, RuleSheet> set, string hint) => Ui.Input(value, v => Set(s => set(s, v)), hint, 8000, true);
        var target = Ui.Input(x.Target?.ToString() ?? "", v => Set(s => s with { Target = int.TryParse(v.Trim(), out var n) ? n : null }), "不固定就留空", 4);
        target.IsEnabled = !x.Low;
        var build = Ui.Btn("用 AI 整理", async () =>
        {
            if ((_sheet ?? _book.Sheet) is not null && !await Shell.Confirm("重新整理要点？", "现有的要点会被替换。", "重新整理")) return;
            Save(_book with { Sheet = await AiLibrary.ReadRules(r => S.Chat(Role.Summary, r), _book) });
            _sheet = null;
            Shell.Toast("要点已整理好，请对照原书核对");
            Refresh();
        }, _book.Sheet is null ? Look.Primary : Look.Secondary, Icon.Sparkle24, "整理中…");
        actions = Ui.Right(Ui.Btn("放弃修改", () =>
        {
            _sheet = null;
            Refresh();
        }), Ui.Btn("保存要点", () =>
        {
            Save(_book with { Sheet = _sheet!.Checked() });
            _sheet = null;
            Shell.Toast("已保存");
            Refresh();
        }, Look.Primary));
        actions.Visibility = _sheet is null ? Visibility.Collapsed : Visibility.Visible;
        return Ui.Panel("规则要点", build,
            Ui.Muted("要点用于车卡和默认检定。书很长时，AI 主持靠要点和目录把握规则，具体条文再到书里查。不填也能使用。"),
            Ui.Fields(
                Ui.Field("检定骰", Ui.Input(x.Dice, v => Set(s => s with { Dice = v }), "例如 2D6、1D100", 40)),
                Ui.Field("成功条件", Ui.Select([new("0", "骰子加数值，达到目标"), new("1", "骰子不大于数值")], x.Low ? "1" : "0", v =>
                {
                    Set(s => s with { Low = v == "1" });
                    target.IsEnabled = v != "1";
                })),
                Ui.Field("固定目标值", target),
                Ui.Field("新角色生命", Ui.Number(x.Hp, v => Set(s => s with { Hp = v }), 0, 999), "0 表示书里没有写")),
            Ui.Field("属性与默认值", Box(RuleSheet.MapText(x.Stats), (s, v) => s with { Stats = RuleSheet.ParseMap(v) }, "例如：体魄 1，身手 1")),
            Ui.Field("技能与默认值", Box(RuleSheet.MapText(x.Skills), (s, v) => s with { Skills = RuleSheet.ParseMap(v) }, "例如：搏斗 0，潜行 0")),
            Ui.Field("资源", Box(RuleSheet.ResourceText(x.Resources), (s, v) => s with { Resources = RuleSheet.ParseResources(v) }, "例如：法力 5 长休，运气 3")),
            Ui.Field("规则摘要", Ui.Input(x.Summary, v => Set(s => s with { Summary = v }), "检定、战斗、受伤与恢复的要点", RuleSheet.MaxSummary, true)),
            actions,
            Ui.Row(Ui.Btn("导出规则包", () =>
            {
                if (Ui.SaveFile($"{_book.Title}.json", System.Text.Encoding.UTF8.GetBytes(RulePack.Write(_book)), "规则包|*.json")) Shell.Toast("规则包已导出");
            }, icon: Icon.ArrowUpload24), Ui.Muted("规则包可以分享，也可以在手机上导入。")));
    }

    // ---------- 正文 ----------

    private VStack Editor()
    {
        Flow actions = null!;
        var text = Ui.Input(_draft ?? _book.Text, v =>
        {
            _draft = v == _book.Text ? null : v;
            actions.Visibility = _draft is null ? Visibility.Collapsed : Visibility.Visible;
        }, multiline: true).Name("正文").Story();
        text.MinHeight = 420;
        text.MaxHeight = 560;
        actions = Ui.Right(
            Ui.Btn("放弃修改", () => text.Text = _book.Text),
            Ui.Btn("保存修改", () =>
            {
                // 正文变了，旧索引不再可信
                Save(_book with { Text = text.Text, Index = null });
                _draft = null;
                Shell.Toast("已保存");
                Refresh();
            }, Look.Primary));
        actions.Visibility = _draft is null ? Visibility.Collapsed : Visibility.Visible;
        return Ui.Col(10, text, actions);
    }

    private VStack Lore()
    {
        void Patch(string entry, Func<LoreEntry, LoreEntry> change) => Save(_book with { Entries = [.. _book.Entries.Select(e => e.Id == entry ? change(e) : e)] });
        static List<string> Words(string s) => [.. s.Split(',', '，').Select(x => x.Trim()).Where(x => x.Length > 0)];
        UIElement Fields(LoreEntry e)
        {
            // 失去焦点时才保存，避免每敲一个字都写库
            FrameworkElement Box(string value, Func<LoreEntry, string, LoreEntry> set, bool multiline = false)
            {
                var t = Ui.Input(value, _ => { }, multiline: multiline);
                if (multiline) t.Story();
                t.LostKeyboardFocus += (_, _) => Patch(e.Id, x => set(x, t.Text));
                return t;
            }
            return Ui.Col(12,
                Ui.Fields(Ui.Field("标题", Box(e.Title, (x, v) => x with { Title = v })), Ui.Field("关键词", Box(string.Join('，', e.Keys), (x, v) => x with { Keys = Words(v) }), "用逗号分隔"),
                    Ui.Field("内容", Box(e.Content, (x, v) => x with { Content = v }, true)).Wide()),
                Ui.Row(Ui.Check("启用", e.Enabled, v => Patch(e.Id, x => x with { Enabled = v })), Ui.Check("常驻（不需要关键词）", e.Constant, v => Patch(e.Id, x => x with { Constant = v })),
                    Ui.Btn("删除词条", () =>
                    {
                        Save(_book with { Entries = [.. _book.Entries.Where(x => x.Id != e.Id)] });
                        Refresh();
                    })));
        }
        return Ui.Col(8, [
            .. _book.Entries.Select(e => Ui.LazyFold($"{e.Title}{(e.Enabled ? "" : "（停用）")}{(e.Constant ? "（常驻）" : "")}", () => Fields(_book.Entries.Find(x => x.Id == e.Id) ?? e))),
            Ui.Row(Ui.Btn("添加词条", () =>
            {
                Save(_book with { Entries = [.. _book.Entries, new() { Id = Guid.NewGuid().ToString(), Title = "新词条" }] });
                Refresh();
            }, icon: Icon.Add24)),
        ]);
    }
}
