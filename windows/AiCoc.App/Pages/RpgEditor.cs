namespace AiCoc.App.Pages;

public interface ICardEditor
{
    UIElement View { get; }
    bool Dirty { get; }
    /// <summary>检查并返回结果，不合要求时抛出 CocException。</summary>
    Character Result();
    void Saved();

    static ICardEditor For(Character c) => c.Rpg is null ? new CharacterEditor(c) : new RpgEditor(c);
}

/// <summary>D&amp;D、赛博朋克和通用规则的角色卡编辑器。</summary>
public sealed class RpgEditor : ICardEditor
{
    private readonly ContentControl _view = new() { Focusable = false };
    private readonly List<Action> _updates = [];
    private readonly RpgSystem _def;
    private readonly bool _dnd, _cp, _free;
    private Character _c;
    private string _items;

    public UIElement View => _view;
    public bool Dirty { get; private set; }

    public RpgEditor(Character c)
    {
        _c = c;
        _def = RpgSystem.Of(c.System);
        (_dnd, _cp, _free) = (c.System == RuleSystem.Dnd5e, c.System == RuleSystem.Cpred, c.System == RuleSystem.Custom);
        _items = string.Join('\n', c.Items);
        Build();
        Dirty = false;
    }

    private RpgSheet R => _c.Rpg!;
    private void Set(Character c)
    {
        _c = c;
        Dirty = true;
        foreach (var u in _updates) u();
    }
    private void SetR(RpgSheet r) => Set(_c with { Rpg = r });

    public Character Result()
    {
        var name = _c.Name.Trim();
        if (name.Length == 0) throw new CocException("请填写姓名");
        if (_c.Hp > _c.HpMax) throw new CocException("当前生命不能超过上限");
        return (_c with { Name = name }).WithItems(_items.Split('\n')).Validated();
    }
    public void Saved() => Dirty = false;

    private void Build()
    {
        _updates.Clear();
        _view.Content = Ui.Col(16, Basics(), Numbers(), _free ? Pairs("技能", "技能名", () => R.Skills, m => SetR(R with { Skills = m })) : SkillPanel(), EditorParts.Weapons(() => _c, Set, _dnd
                ? (new() { Name = "新武器", Skill = "力量", Damage = "1D8" }, "攻击属性", "技能栏写攻击所用的属性：力量、敏捷，或“灵巧”取较高的一项；魔法武器写“力量+1”。伤害只写骰子，属性加值会自动加上。")
                : _cp ? (new() { Name = "新武器", Skill = "手枪", Damage = "3D6" }, "技能", "技能栏写攻击所用的技能，精良武器可以写“手枪+1”。")
                : (new() { Name = "新武器", Skill = "", Damage = "1D6" }, "技能或属性", "伤害写成骰子，如 1D8+2。")),
            Resources(), Story());
    }

    private Border Basics()
    {
        VStack Text(string label, string value, Func<Character, string, Character> set, int max) => Ui.Field(label, Ui.Input(value, v => Set(set(_c, v)), max: max));
        return Ui.Panel("基本信息", _dnd ? Ui.Btn("升一级", () =>
        {
            var (next, note) = RpgChargen.LevelUp(_c);
            Set(next);
            Build();
            Shell.Current.Toast(note);
        }, icon: Icon.ArrowUp24) : null,
            Ui.Muted($"规则：{RpgSystem.Label(_c.System)}"),
            EditorParts.Face(() => _c, Set),
            Ui.Fields(
                Text("姓名", _c.Name, (c, v) => c with { Name = v }, 60), Text(_def.ClassName, _c.Occupation, (c, v) => c with { Occupation = v }, 60),
                Text(_def.OriginName, R.Origin, (c, v) => c with { Rpg = c.Rpg! with { Origin = v } }, 60), Ui.Field(_def.LevelName, Ui.Number(R.Level, v => SetR(R with { Level = v }), 0, 99)),
                Ui.Field("年龄", Ui.Number(_c.Age, v => Set(_c with { Age = v }), 1)), Text("性别", _c.Gender, (c, v) => c with { Gender = v }, 20),
                Text("玩家", _c.PlayerName, (c, v) => c with { PlayerName = v }, 60)));
    }

    private TextBlock Live(Func<string> text)
    {
        var t = Ui.Muted(text(), 12);
        _updates.Add(() => t.Text = text());
        return t;
    }

    private VStack Numbers()
    {
        var summary = Ui.Muted("");
        void Sum() => summary.Text = string.Join("　", RpgRules.Summary(_c));
        _updates.Add(Sum);
        Sum();
        var state = Ui.Panel("状态", null, Ui.Stats(112,
            Ui.StatBox("当前生命", Ui.Number(_c.Hp, v => Set(_c with { Hp = v }), name: "当前生命")),
            Ui.StatBox("生命上限", Ui.Number(_c.HpMax ?? 1, v => Set(_c with { HpMax = v }), 1, name: "生命上限")),
            Ui.StatBox(_dnd ? "护甲等级" : _cp ? "躯干护甲" : "护甲", Ui.Number(R.Armor, v => SetR(R with { Armor = v }), name: "护甲")),
            _cp ? Ui.StatBox("头部护甲", Ui.Number(R.HeadArmor, v => SetR(R with { HeadArmor = v }), name: "头部护甲")) : null,
            _cp ? Ui.StatBox("当前幸运", Ui.Number(_c.Luck, v => Set(_c with { Luck = v }), name: "当前幸运")) : null), summary);
        if (_free) return Ui.Col(16, state, Pairs("属性", "属性名", () => R.Stats, m => SetR(R with { Stats = m })));
        return Ui.Col(16, Ui.Panel("属性", null, Ui.Stats(104, _def.Stats.Select(UIElement? (k) => Ui.StatBox(k,
            Ui.Number(R.Stats.GetValueOrDefault(k), v => SetR(R with { Stats = new(R.Stats) { [k] = v } }), 0, _dnd ? 30 : 20, k), _dnd ? Live(() => RpgRules.Signed(RpgRules.Mod(R.Stats.GetValueOrDefault(k)))) : null))),
            !_dnd ? null : Ui.Text("熟练的豁免", 14, true),
            !_dnd ? null : new Columns { MinColumn = 110, Spacing = 4 }.With(_def.Stats.Select(k => Ui.Check(k, R.Saves.Contains(k), on => SetR(R with { Saves = on ? [.. R.Saves, k] : [.. R.Saves.Where(x => x != k)] })).Name($"{k}豁免")))), state);
    }

    /// <summary>通用规则的属性与技能：名称和数值都可以自己定。</summary>
    private Border Pairs(string title, string label, Func<Dictionary<string, int>> get, Action<Dictionary<string, int>> set)
    {
        var rows = new Columns { MinColumn = 230, Spacing = 6 };
        void Rebuild()
        {
            rows.Children.Clear();
            foreach (var (k, v) in get())
                rows.Children.Add(Ui.Box(Ui.Row(Ui.Text(k).Grow(80), Ui.Number(v, n => set(new(get()) { [k] = n }), -999, 999, k), Ui.IconBtn(Icon.Delete24, $"删除{k}", () =>
                {
                    var m = new Dictionary<string, int>(get());
                    m.Remove(k);
                    set(m);
                    Rebuild();
                    return Task.CompletedTask;
                })), "Panel2", null, 10, 4));
            if (rows.Children.Count == 0) rows.Children.Add(Ui.Muted($"还没有{title}。"));
        }
        Rebuild();
        var name = Ui.Input("", _ => { }, label, 40).Name(label);
        return Ui.Panel(title, null, rows, Ui.Row(name.Grow(160), Ui.Btn($"添加{title}", () =>
        {
            var n = RpgRules.Canonical(_c.System, name.Text);
            if (n.Length == 0) return;
            if (!get().ContainsKey(n)) set(new(get()) { [n] = 0 });
            name.Text = "";
            Rebuild();
        })));
    }

    private Border SkillPanel()
    {
        var rows = new Columns { MinColumn = 250, Spacing = 6 };
        void SetSkill(string k, int v)
        {
            var m = new Dictionary<string, int>(R.Skills) { [k] = v };
            if (v == 0 && _def.Skills.ContainsKey(k)) m.Remove(k);
            SetR(R with { Skills = m });
        }
        void AddRow(string k, int at = -1)
        {
            var stat = _def.Skills.GetValueOrDefault(k.Split(':')[0])?.Stat ?? "";
            var total = Ui.Num("", 14, true);
            total.MinWidth = 40;
            total.TextAlignment = TextAlignment.Right;
            void Update() => total.Text = _dnd ? RpgRules.Signed(RpgRules.Resolve(_c, k).Modifier) : RpgRules.Resolve(_c, k).Modifier.ToString();
            FrameworkElement input = _dnd ? Ui.Select([new("0", "—"), new("1", "熟练"), new("2", "专精")], Math.Clamp(R.Skills.GetValueOrDefault(k), 0, 2).ToString(), v => SetSkill(k, int.Parse(v))).Name(k)
                : Ui.Number(R.Skills.GetValueOrDefault(k), v => SetSkill(k, v), 0, 20, k);
            var row = Ui.Box(Ui.Row(Ui.Text(k).Grow(80), Ui.Muted(stat, 12), input, total), "Panel2", null, 10, 4);
            row.Tag = k;
            rows.Children.Insert(at < 0 ? rows.Children.Count : at, row);
            if (!R.Skills.ContainsKey(k) && stat.Length == 0) return;
            _updates.Add(Update);
            Update();
        }
        foreach (var k in _def.Skills.Keys.Concat(R.Skills.Keys).Distinct().OrderByDescending(k => R.Skills.GetValueOrDefault(k))) AddRow(k);
        var filter = Ui.Input("", v =>
        {
            foreach (FrameworkElement row in rows.Children) row.Visibility = ((string)row.Tag).Contains(v.Trim()) ? Visibility.Visible : Visibility.Collapsed;
        }, "查找技能").Name("查找技能");
        filter.Width = 180;
        var extra = Ui.Input("", _ => { }, _dnd ? "添加其他熟练项，如 盗贼工具" : "添加专精，如 语言:日语", 40).Name("添加技能");
        return Ui.Panel("技能", filter, rows, Ui.Row(extra.Grow(200), Ui.Btn("添加", () =>
        {
            var k = RpgRules.Canonical(_c.System, extra.Text);
            if (k.Length == 0) return;
            if (!rows.Children.Cast<FrameworkElement>().Any(r => (string)r.Tag == k))
            {
                SetSkill(k, 1);
                AddRow(k, 0);
            }
            extra.Text = "";
        })));
    }

    private Border Resources()
    {
        var rows = new VStack { Spacing = 8 };
        void Rebuild()
        {
            rows.Children.Clear();
            for (var n = 0; n < R.Resources.Count; n++)
            {
                var i = n;
                var x = R.Resources[i];
                void Edit(Func<RpgResource, RpgResource> f) => SetR(R with { Resources = [.. R.Resources.Select((r, j) => j == i ? f(r) : r)] });
                rows.Children.Add(Ui.Box(Ui.Row(new Columns { MinColumn = 110, Spacing = 10 }.With(
                    Ui.Field("名称", Ui.Input(x.Name, v => Edit(r => r with { Name = v }), max: 40)), Ui.Field("当前", Ui.Number(x.Cur, v => Edit(r => r with { Cur = v }), 0, 9999)),
                    Ui.Field("上限", Ui.Number(x.Max, v => Edit(r => r with { Max = v }), 0, 9999)),
                    Ui.Field("恢复", Ui.Select([new("None", "不自动恢复"), new("Short", "短休"), new("Long", "长休")], x.Rest.ToString(), v => Edit(r => r with { Rest = Enum.Parse<RestKind>(v) })))).Grow(300),
                    Ui.IconBtn(Icon.Delete24, $"删除{x.Name}", () =>
                    {
                        SetR(R with { Resources = [.. R.Resources.Where((_, j) => j != i)] });
                        Rebuild();
                        return Task.CompletedTask;
                    })), "Panel2", null, 12, 6));
            }
            if (R.Resources.Count == 0) rows.Children.Add(Ui.Muted("没有资源。法术位、法力、人性等都可以记在这里。"));
        }
        Rebuild();
        return Ui.Panel("资源", Ui.Btn("添加资源", () =>
        {
            var name = "新资源";
            for (var i = 2; R.Resources.Any(r => r.Name == name); i++) name = $"新资源 {i}";
            SetR(R with { Resources = [.. R.Resources, new(name, 1, 1, RestKind.Long)] });
            Rebuild();
        }, icon: Icon.Add24), rows);
    }

    private Border Story()
    {
        var features = Ui.Input(R.Features, v => SetR(R with { Features = v }), max: 20000, multiline: true).Story();
        features.MinHeight = 140;
        return EditorParts.Story(() => _c, Set, _items, v =>
        {
            _items = v;
            Dirty = true;
        }, Ui.Field(_dnd ? "能力、专长与法术" : _cp ? "义体、装备与人脉" : "能力与特性", features, "AI 主持时会读到这里，写清效果会更准确。"));
    }
}

/// <summary>两种编辑器共用的部分。</summary>
internal static class EditorParts
{
    public static Flow Face(Func<Character> get, Action<Character> set)
    {
        var avatar = new ContentControl { Focusable = false, Content = Ui.Avatar(get(), 64) };
        void Change(string? url)
        {
            set(get() with { Avatar = url });
            avatar.Content = Ui.Avatar(get(), 64);
        }
        return Ui.Row(avatar,
            Ui.Btn("更换头像", () =>
            {
                if (Ui.PickFiles("选择图片", [".png", ".jpg", ".jpeg", ".bmp", ".webp"]) is [var f]) Change(Ui.MakeAvatar(File.ReadAllBytes(f)));
            }),
            Ui.Btn("移除", () => Change(null)));
    }

    public static Border Weapons(Func<Character> get, Action<Character> set, (Weapon Fresh, string Skill, string Hint) o)
    {
        var rows = new VStack { Spacing = 8 };
        void Rebuild()
        {
            rows.Children.Clear();
            for (var n = 0; n < get().Weapons.Count; n++)
            {
                var i = n;
                var w = get().Weapons[i];
                void Edit(Func<Weapon, Weapon> f) => set(get() with { Weapons = [.. get().Weapons.Select((x, j) => j == i ? f(x) : x)] });
                rows.Children.Add(Ui.Box(Ui.Row(new Columns { MinColumn = 130, Spacing = 10 }.With(
                    Ui.Field("名称", Ui.Input(w.Name, v => Edit(x => x with { Name = v }), max: 60)), Ui.Field(o.Skill, Ui.Input(w.Skill, v => Edit(x => x with { Skill = v }), max: 40)),
                    Ui.Field("伤害", Ui.Input(w.Damage, v => Edit(x => x with { Damage = v }), max: 60)), Ui.Field("射程", Ui.Input(w.Range, v => Edit(x => x with { Range = v }), max: 30))).Grow(300),
                    Ui.IconBtn(Icon.Delete24, $"删除{w.Name}", () =>
                    {
                        set(get() with { Weapons = [.. get().Weapons.Where((_, j) => j != i)] });
                        Rebuild();
                        return Task.CompletedTask;
                    })), "Panel2", null, 12, 6));
            }
        }
        Rebuild();
        return Ui.Panel("武器", Ui.Btn("添加武器", () =>
        {
            set(get() with { Weapons = [.. get().Weapons, o.Fresh] });
            Rebuild();
        }, icon: Icon.Add24), rows, Ui.Muted(o.Hint));
    }

    public static Border Story(Func<Character> get, Action<Character> set, string items, Action<string> onItems, UIElement? first = null)
    {
        var story = Ui.Input(get().Backstory, v => set(get() with { Backstory = v }), max: 20000, multiline: true).Story();
        story.MinHeight = 180;
        VStack Trait(string label, string hint, Func<Persona, string> read, Func<Persona, string, Persona> write) => Ui.Field(label, Ui.Input(read(get().Persona ?? new()), v =>
        {
            var next = write(get().Persona ?? new(), v);
            set(get() with { Persona = next.Empty ? null : next });
        }, hint, Persona.Max, true).Name(label));
        return Ui.Panel("物品与背景", null, first,
            Ui.Field("随身物品", Ui.Input(items, v => onItems(v.Replace("\r", "")), multiline: true), "每行一件，数量写作“绷带×3”。分类、重量、装备和容器在“背包”里整理。"),
            Ui.Field("现金与资产", Ui.Input(get().Cash, v => set(get() with { Cash = v }), max: 200)), Ui.Field("背景故事", story),
            Ui.Text("立场", 14, true), Ui.Muted("可以不填，主要给 AI 扮演的同伴用。只有本人和 KP 看得到。", 12),
            Ui.Fields(
                Trait("在意的事", "例如：失踪的妹妹", p => p.Cares, (p, v) => p with { Cares = v }), Trait("底线", "例如：不伤害病人", p => p.Line, (p, v) => p with { Line = v }),
                Trait("说话习惯", "例如：紧张时会讲冷笑话", p => p.Voice, (p, v) => p with { Voice = v }), Trait("心事", "例如：想找回父亲的怀表", p => p.Want, (p, v) => p with { Want = v })));
    }
}
