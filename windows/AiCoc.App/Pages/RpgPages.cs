using AiCoc.Core.Engine;

namespace AiCoc.App.Pages;

/// <summary>多规则共用的小工具。</summary>
internal static class RpgUi
{
    public static readonly RuleSystem[] All = [RuleSystem.Coc7, RuleSystem.Dnd5e, RuleSystem.Cpred, RuleSystem.Custom];
    public static IEnumerable<Option> Options(IEnumerable<RuleSystem>? of = null) => (of ?? All).Select(s => new Option(s.ToString(), RpgSystem.ShortLabel(s)));

    /// <summary>上次用的规则，下次默认选它。</summary>
    public static RuleSystem Last
    {
        get => Program.Services.Store.Setting<RuleSystem>("lastSystem");
        set => Program.Services.Store.SetSetting("lastSystem", value);
    }

    public static Flow Pick(RuleSystem value, Action<RuleSystem> onChange, IEnumerable<RuleSystem>? of = null) => Ui.Segments(Options(of), value.ToString(), v =>
    {
        var s = Enum.Parse<RuleSystem>(v);
        Last = s;
        onChange(s);
    });

    public static string Subtitle(Character c) => string.Join(" · ", (c.Rpg is { } r
        ? new[] { r.Origin, c.Occupation, c.System == RuleSystem.Custom && r.Level <= 1 ? "" : c.System == RuleSystem.Cpred ? $"职业等级 {r.Level}" : $"{r.Level} 级", $"生命 {c.HpMax}" }
        : [c.Occupation, $"{c.Age} 岁", $"理智 {c.San}"]).Where(x => x.Length > 0));

    /// <summary>选择要载入的示例。</summary>
    public static async Task Samples(Action done)
    {
        Action close = () => { };
        UIElement One(RuleSystem s, string text) => Ui.Line(Ui.Col(2, Ui.Text(RpgSystem.Label(s), 14, true), Ui.Muted(text)), Ui.Btn($"载入 {RpgSystem.ShortLabel(s)} 示例", () =>
        {
            Program.Services.Store.InstallSamples(s);
            Last = s;
            Shell.Current.Toast(s == RuleSystem.Custom ? "已载入示例规则书，开局时选“通用规则”即可使用" : "已载入一份短模组和两张示例卡");
            close();
            done();
        }, Look.Primary));
        await Shell.Current.Dialog("载入示例", Ui.Col(10,
            One(RuleSystem.Coc7, "《雾钟》：1925 年的海岛与一口不该停下的钟。"),
            Ui.Line(Ui.Col(2, Ui.Text("克苏鲁的呼唤（长篇）", 14, true), Ui.Muted("《青潮公馆》：1926 年江南运河古镇，可玩满一晚的原创调查模组（3–4 小时，同时补齐示例卡）。")), Ui.Btn("载入长篇示例", () =>
            {
                Program.Services.Store.InstallLongSample();
                Last = RuleSystem.Coc7;
                Shell.Current.Toast("已载入长篇示例模组《青潮公馆》和示例角色卡");
                close();
                done();
            }, Look.Primary)),
            One(RuleSystem.Dnd5e, "《磨坊下的灯》：1 级冒险，小镇磨坊底下有什么醒了。"),
            One(RuleSystem.Cpred, "《静默频道》：天亮之前，让一家电台重新开口。"),
            One(RuleSystem.Custom, "《灯火轻规则》：一本两页长的规则书，演示怎样用自己的规则。")), opened: x => close = x);
    }

    /// <summary>这套规则能用的规则书。</summary>
    public static List<Book> RuleBooks(RuleSystem s) => [.. Program.Services.Store.Books().Where(b => b.Role == BookRole.Rules && (b.System is null || b.System == s))];
}

/// <summary>D&amp;D 与赛博朋克的手动车卡，所有选项在一页里完成。</summary>
public sealed class RpgCreatePage : PageView
{
    private readonly RpgSystem _def;
    private readonly bool _dnd;
    private RpgSpec _x;
    private string _method = "array", _story = "", _search = "";
    private int[] _pool;
    private bool _saved, _touched;

    public RpgCreatePage(RuleSystem system)
    {
        _def = RpgSystem.Of(system);
        _dnd = system == RuleSystem.Dnd5e;
        _pool = _def.Scores;
        _x = RpgChargen.Suggest(system, _dnd ? "战士" : _def.Classes[0].Name);
    }

    public override string Title => $"手动车卡：{_def.Short}";
    public override string Section => "characters";
    public override async Task<bool> CanLeave() => _saved || !_touched || await Shell.Confirm("放弃这张卡？", "还没有保存。", "放弃", true);

    private RpgSpec Fresh(string cls, string origin, int level) => RpgChargen.Suggest(_x.System, cls, origin, level, _dnd ? _pool : null) with { Name = _x.Name };

    public override void Refresh()
    {
        var updates = new List<Action>();
        var errors = Ui.Text("", color: "Danger");
        var preview = Ui.Text("");
        var save = Ui.Btn("保存角色卡", () =>
        {
            var c = RpgChargen.Build(_x) with { Backstory = _story };
            S.Store.Save(c.Validated());
            _saved = true;
            Shell.Replace(new CharacterPage(c.Id));
        }, Look.Primary, Icon.Save24);

        void Update()
        {
            var problems = Problems();
            errors.Text = string.Join('\n', problems);
            errors.Visibility = problems.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            save.IsEnabled = problems.Count == 0 && _x.Name.Trim().Length > 0;
            if (problems.Count == 0)
            {
                var c = RpgChargen.Build(_x);
                preview.Text = $"生命 {c.HpMax}　{string.Join("　", RpgRules.Summary(c))}{(c.System == RuleSystem.Cpred ? $"　幸运 {c.Luck}" : "")}\n{string.Join("；", c.Rpg!.Resources.Select(r => $"{r.Name} {r.Max}"))}";
            }
            else preview.Text = "选择合规后，这里会显示生命、护甲等数值。";
            foreach (var u in updates) u();
        }
        void Set(RpgSpec x)
        {
            _x = x;
            _touched = true;
            Update();
        }
        void Rebuild(RpgSpec x)
        {
            _x = x;
            _touched = true;
            Refresh();
        }

        var cls = _def.Class(_x.Class)!;
        var origin = Array.Find(_def.Origins, o => o.Name == _x.Origin)!;
        Content = Ui.Col(16,
            RpgUi.Pick(_x.System, s => Shell.Replace(CreatePages.For(s))),
            Ui.Panel("人物", null,
                Ui.Fields(
                    Ui.Field("姓名", Ui.Input(_x.Name, v => Set(_x with { Name = v }), max: 60)),
                    Ui.Field(_def.ClassName, Ui.Select(_def.Classes.Select(c => new Option(c.Name, c.Name)), _x.Class, v => Rebuild(Fresh(v, _x.Origin, _x.Level)))),
                    Ui.Field(_def.OriginName, Ui.Select(_def.Origins.Select(o => new Option(o.Name, o.Name)), _x.Origin, v => Rebuild(RpgChargen.Fit(_x with { Origin = v })))),
                    Ui.Field(_def.LevelName, Ui.Number(_x.Level, v => Set(_x with { Level = v }), 1, _dnd ? 20 : 10))),
                cls.Note.Length > 0 ? Ui.Muted($"{(cls.Ability.Length > 0 ? $"{cls.Ability}：" : "")}{cls.Note}") : null,
                origin.Note.Length > 0 ? Ui.Muted($"{origin.Name}：{origin.Note}") : null,
                preview),
            _dnd ? DndStats(updates, Set) : CpStats(updates, Set),
            _dnd ? DndSkills(updates, Set, cls, origin) : CpSkills(updates, Set, cls),
            Ui.Panel("装备", null,
                new Columns { MinColumn = 220, Spacing = 4 }.With(_def.Weapons.Select(w => Ui.Check($"{w.Name}（{w.Damage}，{w.Range}）", _x.Weapons.Contains(w.Name), on =>
                    Set(_x with { Weapons = on ? [.. _x.Weapons, w.Name] : [.. _x.Weapons.Where(n => n != w.Name)] })))),
                Ui.Fields(Ui.Field("护甲", Ui.Select(_def.Armors.Select(a => new Option(a.Name, a.Value > 0 ? $"{a.Name}（{a.Value}）" : a.Name)), _x.Armor, v => Set(_x with { Armor = v })))),
                _dnd ? Ui.Check("盾牌（护甲等级 +2）", _x.Shield, v => Set(_x with { Shield = v })) : null),
            Ui.Panel("背景故事", null, Ui.Input(_story, v => _story = v, max: 20000, multiline: true).Name("背景故事"), Ui.Muted("法术、专长、义体等，保存后可以在角色卡里填写。")),
            errors, Ui.Right(Ui.Btn("恢复推荐配置", () => Rebuild(Fresh(_x.Class, _x.Origin, _x.Level))), save));
        Update();
    }

    private List<string> Problems()
    {
        var problems = RpgChargen.Check(_x);
        if (_dnd && _method == "buy")
        {
            var cost = RpgChargen.PointCost(_def.Stats.Select(k => _x.Stats.GetValueOrDefault(k)));
            if (cost is null) problems.Add("购点时每项属性须在 8–15 之间");
            else if (cost > 27) problems.Add($"购点共 27 点，当前花费 {cost} 点");
        }
        return problems;
    }

    private Border DndStats(List<Action> updates, Action<RpgSpec> set)
    {
        var sum = Ui.Muted("");
        updates.Add(() => sum.Text = _method switch
        {
            "buy" => $"共 27 点，8 分不花点数，15 分花 9 点。已花 {RpgChargen.PointCost(_def.Stats.Select(k => _x.Stats[k]))?.ToString() ?? "—"} 点。",
            _ => $"把 {string.Join('、', _pool)} 分给六项属性，选一个值时会与原来持有它的属性对调。",
        });
        UIElement Cell(string k) => _method == "buy"
            ? Ui.Number(_x.Stats[k], v => set(_x with { Stats = new(_x.Stats) { [k] = v } }), 8, 15, k)
            : Ui.Select(_pool.Distinct().Select(v => new Option(v.ToString(), v.ToString())), _x.Stats[k].ToString(), t =>
            {
                var v = int.Parse(t);
                if (v == _x.Stats[k]) return;
                var other = _def.Stats.First(o => o != k && _x.Stats[o] == v);
                set(_x with { Stats = new(_x.Stats) { [other] = _x.Stats[k], [k] = v } });
                Refresh();
            }).Name(k);
        return Ui.Panel("属性", null, Ui.Segments([new("array", "标准数列"), new("roll", "掷骰"), new("buy", "购点")], _method, m =>
        {
            _method = m;
            _pool = m == "roll" ? RpgChargen.RollScores() : _def.Scores;
            _x = _x with { Stats = Fresh(_x.Class, _x.Origin, _x.Level).Stats };
            Refresh();
        }), sum, Ui.Stats(112, _def.Stats.Select(UIElement? (k) =>
        {
            var foot = Ui.Muted("", 12);
            updates.Add(() =>
            {
                if (RpgChargen.Check(_x).Count > 0) return;
                var v = RpgChargen.Build(_x).Rpg!.Stats[k];
                foot.Text = $"最终 {v}（{RpgRules.Signed(RpgRules.Mod(v))}）";
            });
            return Ui.StatBox(k, Cell(k), foot);
        })), _method != "roll" ? null : Ui.Row(Ui.Btn("重新掷骰", () =>
        {
            _pool = RpgChargen.RollScores();
            _x = _x with { Stats = Fresh(_x.Class, _x.Origin, _x.Level).Stats };
            Refresh();
        }, icon: Icon.ArrowClockwise24)), Ui.Muted("最终值包含种族加值，以及等级带来的属性提升（自动加在职业的优先属性上，可在保存后调整）。", 12));
    }

    private Border CpStats(List<Action> updates, Action<RpgSpec> set)
    {
        var sum = Ui.Num("", 14, true);
        updates.Add(() => sum.Text = $"{_def.Stats.Sum(k => _x.Stats[k])} / {_def.StatPoints}");
        return Ui.Panel("属性", sum, Ui.Muted($"把 {_def.StatPoints} 点分给十项属性，每项 {_def.StatMin}–{_def.StatMax}。"),
            Ui.Stats(104, _def.Stats.Select(UIElement? (k) => Ui.StatBox(k, Ui.Number(_x.Stats[k], v => set(_x with { Stats = new(_x.Stats) { [k] = v } }), 0, 99, k)))));
    }

    private Border DndSkills(List<Action> updates, Action<RpgSpec> set, RpgClass cls, RpgOrigin origin)
    {
        var picks = RpgChargen.SkillPicks(_x);
        var sum = Ui.Num("", 14, true);
        updates.Add(() => sum.Text = $"{_x.Skills.Count(p => p.Value > 0)} / {picks}");
        return Ui.Panel("熟练技能", sum,
            Ui.Muted($"※ 为{cls.Name}可选的技能。{(origin.FreeSkills > 0 ? $"{origin.Name}另有 {origin.FreeSkills} 项不限。" : "")}{(origin.Skills.Length > 0 ? $"{origin.Name}自带{string.Join('、', origin.Skills)}。" : "")}"),
            new Columns { MinColumn = 170, Spacing = 4 }.With(_def.Skills.Keys.Where(k => !origin.Skills.Contains(k) && (origin.FreeSkills > 0 || cls.Skills.Contains(k))).Select(k =>
                Ui.Check($"{k}{(cls.Skills.Contains(k) ? " ※" : "")}（{_def.Skills[k].Stat}）", _x.Skills.GetValueOrDefault(k) > 0, on =>
                {
                    var skills = new Dictionary<string, int>(_x.Skills);
                    if (on) skills[k] = 1;
                    else skills.Remove(k);
                    set(_x with { Skills = skills });
                }))));
    }

    private Border CpSkills(List<Action> updates, Action<RpgSpec> set, RpgClass cls)
    {
        var sum = Ui.Num("", 14, true);
        updates.Add(() => sum.Text = $"{RpgChargen.SkillCost(_x.System, _x.Skills)} / {_def.SkillPoints}");
        var rows = new Columns { MinColumn = 250, Spacing = 6 };
        foreach (var k in _def.Skills.Keys.Concat(_x.Skills.Keys).Distinct().OrderByDescending(k => cls.Skills.Contains(k)).ThenByDescending(k => _def.Required.Contains(k)))
        {
            var (stat, cost) = _def.Skills[k.Split(':')[0]];
            var total = Ui.Num("", 14, true);
            total.MinWidth = 44;
            updates.Add(() => total.Text = $"= {_x.Stats[stat] + _x.Skills.GetValueOrDefault(k)}");
            var row = Ui.Box(Ui.Row(Ui.Text($"{k}{(cost > 1 ? " ×2" : "")}{(cls.Skills.Contains(k) ? " ※" : "")}", bold: cls.Skills.Contains(k)).Grow(100), Ui.Muted(stat, 12), Ui.Number(_x.Skills.GetValueOrDefault(k), v =>
            {
                var skills = new Dictionary<string, int>(_x.Skills) { [k] = v };
                if (v == 0) skills.Remove(k);
                set(_x with { Skills = skills });
            }, 0, _def.SkillMax, k), total), "Panel2", null, 10, 4);
            row.Tag = k;
            rows.Children.Add(row);
        }
        void Filter()
        {
            foreach (FrameworkElement row in rows.Children) row.Visibility = ((string)row.Tag).Contains(_search.Trim()) ? Visibility.Visible : Visibility.Collapsed;
        }
        Filter();
        return Ui.Panel("技能", sum, Ui.Muted($"正好用完 {_def.SkillPoints} 点，每项最高 {_def.SkillMax}，标 ×2 的花费加倍。※ 为职业常用技能。{string.Join('、', _def.Required)}至少为 2。"),
            Ui.Input(_search, v =>
            {
                _search = v;
                Filter();
            }, "查找技能").Name("查找技能"), rows);
    }
}

internal static class CreatePages
{
    /// <summary>通用规则没有固定的车卡步骤，直接编辑空白卡。</summary>
    public static PageView For(RuleSystem s) => s switch
    {
        RuleSystem.Coc7 => new CreatePage(),
        RuleSystem.Custom => new ReviewPage(RpgChargen.Blank(s), ["通用规则没有固定的车卡步骤，请按你们的规则填写属性、技能和生命"], null, true),
        _ => new RpgCreatePage(s),
    };
}
