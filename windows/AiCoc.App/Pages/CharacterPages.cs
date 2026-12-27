using AiCoc.Core.Engine;
using AiCoc.Core.Import;

namespace AiCoc.App.Pages;

public sealed class CharactersPage : PageView
{
    private RuleSystem? _filter;

    public override string Title => "角色卡";
    public override string Section => "characters";
    public override IEnumerable<UIElement> Actions =>
    [
        Ui.Btn("导入", Import, icon: Icon.ArrowImport24, busy: "正在读取…"), Ui.Btn("手动车卡", () => Shell.Open(CreatePages.For(RpgUi.Last)), icon: Icon.Edit24),
        Ui.Btn("AI 车卡", AiCreate, Look.Primary, Icon.Sparkle24),
    ];

    public override void Refresh()
    {
        var all = S.Store.Characters();
        var kinds = all.Select(c => c.System).Distinct().Order().ToList();
        if (_filter is { } f && !kinds.Contains(f)) _filter = null;
        Content = Ui.Col(14,
            Ui.Muted("可导入 Excel 半自动卡、.st 文字、酒馆卡（PNG / JSON）、Word 和文字版 PDF。"),
            kinds.Count < 2 ? null : Ui.Segments(RpgUi.Options(kinds).Prepend(new("", "全部")), _filter?.ToString() ?? "", v =>
            {
                _filter = v.Length > 0 ? Enum.Parse<RuleSystem>(v) : null;
                Refresh();
            }),
            all.Count > 0 ? null : Ui.Empty("还没有角色卡。导入一张，或让 AI 按你的设想车一张。"),
            Ui.List(all.Where(c => _filter is null || c.System == _filter).Select(UIElement? (c) => Ui.Item(Ui.Row(Ui.Avatar(c), Ui.Col(2, Ui.Head(c.Name, 16),
                Ui.Muted(kinds.Count > 1 ? $"{RpgSystem.ShortLabel(c.System)} · {RpgUi.Subtitle(c)}" : RpgUi.Subtitle(c))).Grow(120)), c.Name, () => Shell.Open(new CharacterPage(c.Id))))));
    }

    private static async Task Import()
    {
        if (Ui.PickFiles("选择角色卡", Importer.CardTypes) is not [var file]) return;
        var data = await File.ReadAllBytesAsync(file);
        var r = await Task.Run(() => Importer.Card(Path.GetFileName(file), data));
        if (Tavern.IsPng(data)) r.Draft.Avatar = Ui.MakeAvatar(data);
        Shell.Open(ReviewPage.Imported(r, RpgText.Guess(r.Text)));
    }

    private static async Task AiCreate()
    {
        var concept = "";
        var era = "1920s";
        var level = 0;
        var system = RpgUi.Last;
        var rules = RpgUi.RuleBooks(RuleSystem.Custom);
        Book? book = null;
        var about = Ui.Muted("");
        var extra = new ContentControl { Focusable = false };
        void Show()
        {
            about.Text = system switch
            {
                RuleSystem.Coc7 => "属性由程序掷骰，技能点由程序核对，AI 只负责构思和分配。",
                RuleSystem.Custom => rules.Count > 0 ? "选一本规则书，或在设想里写明：有哪些属性和技能、数值范围、检定用什么骰子。" : "请在设想里写明规则：有哪些属性和技能、数值范围、检定用什么骰子。也可以先到资料库导入规则书。",
                _ => "AI 负责构思和分配，点数、生命和护甲由程序核对与计算。",
            };
            level = system == RuleSystem.Cpred ? 4 : 1;
            extra.Content = system switch
            {
                RuleSystem.Coc7 => Ui.Field("时代", Ui.Input(era, v => era = v, max: 30)),
                RuleSystem.Custom => rules.Count == 0 ? null : Ui.Field("规则书", Ui.Select(rules.Select(b => new Option(b.Id, b.Title)).Prepend(new("", "不使用")), book?.Id ?? "", v => book = rules.Find(b => b.Id == v))),
                _ => Ui.Field(RpgSystem.Of(system).LevelName, Ui.Number(level, v => level = v, 1, system == RuleSystem.Dnd5e ? 20 : 10)),
            };
        }
        Show();
        AiCard? card = null;
        var step = Ui.Muted("");
        using var cts = new CancellationTokenSource();
        await Shell.Dialog("AI 车卡", Ui.Col(14,
            RpgUi.Pick(system, v =>
            {
                system = v;
                Show();
            }),
            Ui.Field("你想要什么样的角色", Ui.Input("", v => concept = v, "例如：战后归来、嗜酒但枪法很准的前军医", 6000, true), "一句话就够，也可以留空让它自由发挥。"),
            extra, about, step), "开始车卡",
            async () => card = await AiLibrary.CreateCard(r => S.Chat(Role.Kp, r, ct: cts.Token), new() { System = system, Level = level, Concept = concept, Era = era, Rules = system == RuleSystem.Custom ? book : null, OnStep = s => step.Text = $"正在{s}…" }), close: "取消");
        // 中途关闭对话框时停止请求
        await cts.CancelAsync();
        if (card is not null) Shell.Open(new ReviewPage(card.Character, card.Notes, null));
    }
}

/// <summary>导入或 AI 生成后的核对页，确认后才保存。</summary>
public sealed class ReviewPage(Character character, List<string> notes, CardImport? source, bool blank = false) : PageView
{
    /// <summary>按指定规则解读导入的文件。</summary>
    private static (Character Character, List<string> Notes) Read(CardImport r, RuleSystem system)
    {
        if (r.Direct is { } c && c.System == system) return (c, []);
        if (system == RuleSystem.Coc7) return (Drafts.ToCharacter(r.Draft), Drafts.Review(r.Draft));
        var x = RpgText.From(system, r);
        return (x.Character, x.Warnings);
    }
    public static ReviewPage Imported(CardImport r, RuleSystem system) => Read(r, system) is var (c, notes) ? new(c, notes, r) : null!;

    private readonly CancellationTokenSource _cts = new();
    private Character _character = character;
    private List<string> _notes = notes;
    private ICardEditor? _editor;
    private bool _saved;
    private string _book = "";

    public override string Title => blank ? "手动车卡：通用规则" : "核对角色卡";
    public override string Section => "characters";
    public override IEnumerable<UIElement> Actions => [Ui.Btn("保存角色卡", async () =>
    {
        S.Store.Save(_editor!.Result());
        _saved = true;
        Shell.Toast("角色卡已保存");
        await Shell.Back();
    }, Look.Primary, Icon.Save24)];

    public override async Task<bool> CanLeave() => _saved || (blank && _editor is not { Dirty: true }) || await Shell.Confirm("不保存就离开？", "这张卡还没有保存，离开后需要重新导入或生成。", "离开", true);
    public override void Closed() => _cts.Cancel();

    private void Replace(Character c, List<string> notes)
    {
        (_character, _notes) = (c, notes);
        Refresh();
    }

    public override void Refresh()
    {
        _editor = ICardEditor.For(_character);
        var rules = blank ? RpgUi.RuleBooks(RuleSystem.Custom).Where(b => b.Sheet is not null).ToList() : [];
        Content = Ui.Col(16, blank ? RpgUi.Pick(_character.System, s => Shell.Replace(CreatePages.For(s))) : null,
            rules.Count == 0 ? null : Ui.Panel("规则书", null, Ui.Fields(Ui.Field("按规则书建卡", Ui.Select(rules.Select(b => new Option(b.Id, b.Title)).Prepend(new("", "不使用")), _book, v => _ = Ui.Attempt(() => UseBook(rules.Find(b => b.Id == v)))))),
                Ui.Muted("属性、技能、资源和生命会按书里的要点填好，再自行调整。")),
            Ui.Notes("请留意", _notes), source is null || source.Direct is not null ? null : Source(source), _editor.View);
    }

    private async Task UseBook(Book? b)
    {
        if (_editor is { Dirty: true } && !await Shell.Confirm("换一本规则书？", "已经填写的内容会被清空。", "清空并更换", true))
        {
            Refresh();
            return;
        }
        _book = b?.Id ?? "";
        Replace(b?.Sheet?.NewCard() ?? RpgChargen.Blank(RuleSystem.Custom), _notes);
    }

    private Border Source(CardImport r)
    {
        var d = r.Draft;
        var system = _character.System;
        Task<Core.Llm.ChatResult> Kp(Core.Llm.ChatRequest q) => S.Chat(Role.Kp, q, ct: _cts.Token);
        var ai = d.Source == CardSource.Tavern
            ? Ui.Btn("AI 补全数值", async () =>
            {
                var x = await AiLibrary.CreateCard(Kp, new() { System = system, Concept = r.Text.Length > 6000 ? r.Text[..6000] : r.Text, Keep = d });
                Replace(x.Character, x.Notes);
            }, Look.Primary, Icon.Sparkle24, "AI 正在补全…")
            : Ui.Btn("用 AI 重新整理", async () =>
            {
                if (system != RuleSystem.Coc7)
                {
                    var y = await AiLibrary.ExtractRpgCard(Kp, system, r.Text, d.Source);
                    Replace(y.Character, y.Warnings);
                    return;
                }
                var x = await AiLibrary.ExtractCard(Kp, r.Text, d.Source);
                Replace(Drafts.ToCharacter(x), Drafts.Review(x));
            }, (system == RuleSystem.Coc7 ? r.NeedsAi : RpgText.From(system, r).NeedsAi) ? Look.Primary : Look.Secondary, Icon.Sparkle24, "AI 正在整理…");
        var lore = r.Lore.Count == 0 ? null : Ui.Btn($"保存内嵌世界书（{r.Lore.Count} 条）", () =>
        {
            S.Store.Save(new Book { Id = Guid.NewGuid().ToString(), Role = BookRole.Story, Kind = BookKind.Lorebook, Title = $"{_character.Name}的世界书", Entries = r.Lore, CreatedAt = Core.Data.Store.Now });
            Shell.Toast("已存入故事书");
        });
        var raw = Ui.Input(r.Text, _ => { }, multiline: true).Name("读取到的原文").Story();
        raw.IsReadOnly = true;
        var pick = Ui.Field("这张卡用的规则", Ui.Segments(RpgUi.Options(), system.ToString(), v =>
        {
            var (c, notes) = Read(r, Enum.Parse<RuleSystem>(v));
            Replace(c, notes);
        }), "识别错了可以在这里改，会重新读取原文。");
        return Ui.Panel("来源", null, pick, Ui.Row(ai, lore), Ui.Fold("查看读取到的原文", raw));
    }
}

public sealed class CharacterPage(string id) : PageView
{
    private Character _c = null!;
    private ICardEditor? _editor;

    public override string Title => _c.Name;
    public override string Section => "characters";
    public override IEnumerable<UIElement> Actions
    {
        get
        {
            yield return Ui.Btn("背包", () =>
            {
                if (_editor!.Dirty) throw new CocException("请先保存这张卡，再整理背包");
                Shell.Open(new CardBagPage(id));
            }, icon: Icon.Backpack24);
            yield return Ui.Btn("导出 JSON", () =>
            {
                var c = _editor!.Result();
                if (Ui.SaveFile($"{c.Name}.json", CardPack.Write(c), "角色卡文件|*.json")) Shell.Toast("角色卡已导出");
            }, icon: Icon.ArrowUpload24);
            if (_c.System == RuleSystem.Coc7)
                yield return Ui.Btn("复制 .st", () =>
                {
                    var st = CardPack.ToSt(_editor!.Result());
                    for (var i = 0; ; i++)
                    {
                        try
                        {
                            Clipboard.SetDataObject(st, false);
                            break;
                        }
                        catch (System.Runtime.InteropServices.COMException) when (i < 4)
                        {
                            Thread.Sleep(20);
                        }
                    }
                    Shell.Toast("已复制 .st 文字");
                }, icon: Icon.Copy24);
            yield return Ui.Btn("复制", () =>
            {
                var name = $"{_c.Name}（副本）";
                S.Store.Save(_c with { Id = Guid.NewGuid().ToString(), Name = name.Length > 60 ? name[..60] : name });
                Shell.Toast("已复制");
            }, icon: Icon.Copy24);
            yield return Ui.Btn("删除", async () =>
            {
                if (!await Shell.Confirm($"删除“{_c.Name}”？", "已经开局的存档不受影响。", "删除", true)) return;
                S.Store.DeleteCharacter(id);
                _editor!.Saved();
                await Shell.Back();
            }, icon: Icon.Delete24);
            yield return Ui.Btn("保存", () =>
            {
                _c = _editor!.Result();
                S.Store.Save(_c);
                _editor.Saved();
                Shell.UpdateHeader();
                Shell.Toast("已保存");
            }, Look.Primary, Icon.Save24);
        }
    }

    public override async Task<bool> CanLeave() => _editor is not { Dirty: true } || await Shell.Confirm("放弃未保存的修改？", ok: "放弃", danger: true);

    public override void Refresh()
    {
        _c = S.Store.Character(id) ?? throw new CocException("这张角色卡已被删除");
        _editor = ICardEditor.For(_c);
        Content = _editor.View;
    }
}

// ---------- 手动车卡 ----------

public sealed class CreatePage : PageView
{
    private static readonly RuleTables T = GameData.Rules;

    private string _method = "roll";
    private Attrs _base = Chargen.RollAttrs();
    private int _age = 28;
    private Dictionary<Attr, int> _split = [];
    private (Attrs Attrs, int Luck, string Edu)? _done;
    private Occupation _occupation = Chargen.Find("记者")!;
    private Allocation _alloc = new();
    private readonly List<string> _extra = [];
    private string _name = "", _story = "";
    private bool _saved;

    public override string Title => _done is null ? "手动车卡：属性" : "手动车卡：职业与技能";
    public override string Section => "characters";
    public override async Task<bool> CanLeave() => _saved || _done is null || await Shell.Confirm("放弃这张卡？", "还没有保存。", "放弃", true);

    public override void Refresh() => Content = _done is { } d ? SkillStep(d.Attrs, d.Luck, d.Edu) : AttrStep();
    private void Next()
    {
        Refresh();
        Shell.UpdateHeader();
    }

    private VStack AttrStep()
    {
        var updates = new List<Action>();
        void Update()
        {
            foreach (var u in updates) u();
        }

        // 属性
        var problems = Ui.Text("", color: "Danger");
        var sum = Ui.Muted("");
        UIElement Cell(Attr k)
        {
            switch (_method)
            {
                case "buy":
                    return Ui.Number(_base[k], v =>
                    {
                        _base = _base.With(k, v);
                        Update();
                    }, 0, 99, Rules.Name(k));
                case "quick":
                    return Ui.Select(T.QuickArray.Distinct().Select(v => new Option(v.ToString(), v.ToString())), _base[k].ToString(), s =>
                    {
                        var v = int.Parse(s);
                        if (v == _base[k]) return;
                        // 与原来持有这个值的属性对调
                        var other = Attrs.All.First(x => x != k && _base[x] == v);
                        _base = _base.With(other, _base[k]).With(k, v);
                        Refresh();
                    }).Name(Rules.Name(k));
                default: return Ui.Num(_base[k].ToString(), 20, true);
            }
        }
        List<string> Problems() => _method == "buy" ? Chargen.CheckPointBuy(_base) : [];
        updates.Add(() =>
        {
            problems.Text = string.Join('\n', Problems());
            problems.Visibility = problems.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            sum.Text = _method switch
            {
                "buy" => $"把 {T.PointBuy.Total} 点分给八项属性，每项 {T.PointBuy.Min}–{T.PointBuy.Max}。当前合计 {Attrs.All.Sum(k => _base[k])}。",
                "quick" => $"把 {string.Join('、', T.QuickArray)} 分给八项属性。选一个值时会与原来持有它的属性对调。",
                _ => "按规则掷出八项属性，不满意可以重掷。",
            };
        });

        // 年龄
        var rule = _age is >= 15 and <= 89 ? Rules.AgeRule(_age) : null;
        var ageBody = new VStack { Spacing = 10 };
        void BuildAge()
        {
            rule = _age is >= 15 and <= 89 ? Rules.AgeRule(_age) : null;
            ageBody.Children.Clear();
            if (rule is null) ageBody.Children.Add(Ui.Text("年龄须在 15–89 岁之间", color: "Danger"));
            else
            {
                var effects = new[]
                {
                    rule.Deduct > 0 ? $"需扣减 {rule.Deduct} 点" : "", rule.AppPenalty > 0 ? $"外貌 −{rule.AppPenalty}" : "", rule.EduPenalty > 0 ? $"教育 −{rule.EduPenalty}" : "",
                    rule.EduChecks > 0 ? $"教育成长检定 {rule.EduChecks} 次" : "", rule.LuckTwice ? "幸运掷两次取高" : "",
                }.Where(x => x.Length > 0);
                ageBody.Children.Add(Ui.Muted(string.Join('；', effects)));
                if (rule.Deduct > 0)
                {
                    var used = Ui.Text("");
                    updates.Add(() => used.Text = $"分配扣减（{_split.Values.Sum()} / {rule?.Deduct}）");
                    ageBody.Children.Add(Ui.Row(used.Grow(120), Ui.Btn("自动分摊", () =>
                    {
                        _split = Chargen.AutoAgeSplit(_base, _age) ?? throw new CocException("属性太低，扣不出这么多点，请调整属性或年龄");
                        BuildAge();
                        Update();
                    })));
                    ageBody.Children.Add(Ui.Stats(110, rule.DeductFrom.Select(UIElement? (k) =>
                    {
                        var foot = Ui.Muted("", 12);
                        updates.Add(() => foot.Text = $"{_base[k]} → {_base[k] - _split.GetValueOrDefault(k)}");
                        return Ui.StatBox(Rules.Name(k), Ui.Number(_split.GetValueOrDefault(k), v =>
                        {
                            _split[k] = v;
                            Update();
                        }, 0, 99, $"{Rules.Name(k)}扣减"), foot);
                    })));
                }
            }
        }
        BuildAge();

        var next = Ui.Btn("确定属性，下一步", () =>
        {
            var r = Rules.ApplyAge(_base, _age, _split);
            _done = (r.Attrs, Chargen.RollLuck(_age), string.Join('；', r.EduRolls.Select(x => x.Gain > 0 ? $"掷 {x.Roll}，教育 +{x.Gain}" : $"掷 {x.Roll}，未成长")));
            _alloc = new();
            Next();
        }, Look.Primary);
        updates.Add(() => next.IsEnabled = rule is not null && Problems().Count == 0 && _split.Values.Sum() == rule.Deduct);
        var view = Ui.Col(16,
            RpgUi.Pick(RuleSystem.Coc7, s => Shell.Replace(CreatePages.For(s))),
            Ui.Panel("属性", null, Ui.Segments([new("roll", "掷骰"), new("buy", "购点"), new("quick", "快速分配")], _method, v =>
            {
                _method = v;
                _base = v switch
                {
                    "roll" => Chargen.RollAttrs(),
                    "quick" => Attrs.From(k => T.QuickArray[(int)k]),
                    _ => new() { STR = 55, CON = 55, SIZ = 60, DEX = 55, APP = 55, INT = 60, POW = 60, EDU = 60 },
                };
                Refresh();
            }), sum, Ui.Stats(104, Attrs.All.Select(UIElement? (k) => Ui.StatBox(Rules.Name(k), Cell(k)))),
                _method != "roll" ? null : Ui.Row(Ui.Btn("重新掷骰", () =>
                {
                    _base = Chargen.RollAttrs();
                    Refresh();
                }, icon: Icon.ArrowClockwise24)), problems),
            Ui.Panel("年龄", null, Ui.Row(Ui.Number(_age, v =>
            {
                if (v == _age) return;
                _age = v;
                _split = [];
                BuildAge();
                Update();
            }, 1, 99, "年龄"), Ui.Text("岁（15–89）")), ageBody),
            Ui.Right(next));
        Update();
        return view;
    }

    private VStack SkillStep(Attrs attrs, int luck, string edu)
    {
        var occ = _occupation;
        var d = Rules.Derive(attrs, _age);
        var fixedSkills = occ.Skills.Where(s => !s.EndsWith(":*", StringComparison.Ordinal)).ToHashSet();
        var updates = new List<Action>();
        var left = Ui.Num("", 14, true);
        var errors = Ui.Text("", color: "Danger");
        var check = Chargen.Check(attrs, occ, _alloc);
        var save = Ui.Btn("保存角色卡", async () =>
        {
            var rest = check.OccupationLeft + check.InterestLeft;
            if (rest > 0 && !await Shell.Confirm($"还有 {rest} 点没有分配，仍要保存吗？")) return;
            var c = Character.Create(_name.Trim(), attrs, _age, Chargen.SkillValues(attrs, _alloc)) with { Occupation = occ.Name, Luck = luck, Backstory = _story };
            S.Store.Save(c);
            _saved = true;
            Shell.Replace(new CharacterPage(c.Id));
        }, Look.Primary, Icon.Save24);
        void Update()
        {
            check = Chargen.Check(attrs, occ, _alloc);
            left.Text = $"职业 {check.OccupationLeft} / {Chargen.OccupationPoints(occ, attrs)}　兴趣 {check.InterestLeft} / {Chargen.InterestPoints(attrs)}";
            errors.Text = string.Join('\n', check.Errors);
            errors.Visibility = check.Errors.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            save.IsEnabled = check.Errors.Length == 0 && _name.Trim().Length > 0;
            foreach (var u in updates) u();
        }
        UIElement Row(string k)
        {
            var total = Ui.Num("", 14, true);
            total.MinWidth = 44;
            total.TextAlignment = TextAlignment.Right;
            updates.Add(() => total.Text = $"= {Skills.Base(k, attrs) + _alloc.Occupation.GetValueOrDefault(k) + _alloc.Interest.GetValueOrDefault(k)}");
            UiTextBox Points(Dictionary<string, int> into, string label)
            {
                var b = Ui.Number(into.GetValueOrDefault(k), v =>
                {
                    if (v > 0) into[k] = v;
                    else into.Remove(k);
                    Update();
                }, name: $"{k}{label}");
                b.MinWidth = 54;
                b.ToolTip = label;
                return b;
            }
            return Ui.Box(Ui.Row(Ui.Text(fixedSkills.Contains(k) ? $"{k} ※" : k, bold: fixedSkills.Contains(k)).Grow(90), Points(_alloc.Occupation, "职业点"), Points(_alloc.Interest, "兴趣点"), total), "Panel2", null, 10, 4);
        }
        var names = new[] { Skills.Credit }.Concat(fixedSkills).Concat(_extra).Concat(Skills.All.Where(s => s != Skills.Mythos)).Distinct();
        var extra = Ui.Input("", _ => { }, "添加专精，如 外语:法语", 40).Name("添加专精");
        var view = Ui.Col(16,
            Ui.Panel("人物", Ui.Btn("重新确定属性", async () =>
            {
                if (!await Shell.Confirm("回到上一步？", "年龄修正和幸运会重新掷骰。")) return;
                _done = null;
                Next();
            }),
                Ui.Text($"{string.Join('　', Attrs.All.Select(k => $"{Rules.Name(k)} {attrs[k]}"))}　幸运 {luck}"),
                Ui.Muted($"生命 {d.HpMax}　魔法 {d.MpMax}　理智 {d.SanStart}　移动 {d.Mov}　伤害加值 {d.Db}{(edu.Length > 0 ? $"\n教育成长：{edu}" : "")}"),
                Ui.Fields(Ui.Field("姓名", Ui.Input(_name, v =>
                {
                    _name = v;
                    Update();
                }, max: 60)), Ui.Field("职业", Ui.Select(T.Occupations.Select(o => new Option(o.Name, o.Name)), occ.Name, v =>
                {
                    _occupation = Chargen.Find(v)!;
                    _alloc = _alloc with { Occupation = [] };
                    Refresh();
                }))),
                Ui.Muted($"本职技能：{Chargen.Describe(occ)}。信用评级 {occ.Credit[0]}–{occ.Credit[1]}。")),
            Ui.Panel("技能点", left, errors, Ui.Muted("两个输入框依次为职业点和兴趣点，※ 为固定的本职技能。"),
                new Columns { MinColumn = 310, Spacing = 6 }.With(names.Select(Row)),
                Ui.Row(extra.Grow(200), Ui.Btn("添加", () =>
                {
                    if (Skills.Normalize(extra.Text) is not { Length: > 0 } n) return;
                    if (!Skills.IsKnown(n)) throw new CocException($"没有“{n}”这个技能。专精写作“大类:名称”，如 外语:法语");
                    if (!_extra.Contains(n)) _extra.Add(n);
                    Refresh();
                }))),
            Ui.Panel("背景故事", null, Ui.Input(_story, v => _story = v, max: 20000, multiline: true).Name("背景故事").Story()),
            Ui.Right(save));
        Update();
        return view;
    }
}
