using System.Globalization;

namespace AiCoc.App.Pages;

/// <summary>角色卡编辑器，导入核对与日常修改共用。</summary>
public sealed class CharacterEditor : ICardEditor
{
    private static readonly StringComparer Zh = StringComparer.Create(CultureInfo.GetCultureInfo("zh-CN"), false);

    private readonly List<Action> _updates = [];
    private readonly Columns _skills = new() { MinColumn = 250, Spacing = 6 };
    private Character _c;
    private string _items;

    public UIElement View { get; }
    public bool Dirty { get; private set; }

    public CharacterEditor(Character c)
    {
        _c = c;
        _items = string.Join('\n', c.Items);
        View = Ui.Col(16, Basics(), Attributes(), SkillPanel(),
            EditorParts.Weapons(() => _c, Set, (new() { Name = "新武器", Damage = "1D3+DB" }, "技能", "伤害可以写 DB。徒手格斗按 1D3+DB 计算，不用另加。")),
            EditorParts.Story(() => _c, Set, _items, v =>
            {
                _items = v;
                Dirty = true;
            }));
        Dirty = false;
    }

    private void Set(Character c)
    {
        _c = c;
        Dirty = true;
        foreach (var u in _updates) u();
    }

    /// <summary>检查并返回结果，不合要求时抛出 CocException。</summary>
    public Character Result()
    {
        var name = _c.Name.Trim();
        if (name.Length == 0) throw new CocException("请填写姓名");
        var items = _items.Split('\n').Select(x => x.Trim()).Where(x => x.Length > 0).ToList();
        return (_c with { Name = name, Items = items }).Validated();
    }
    public void Saved() => Dirty = false;

    private Border Basics()
    {
        VStack Text(string label, string value, Func<Character, string, Character> set, int max) => Ui.Field(label, Ui.Input(value, v => Set(set(_c, v)), max: max));
        return Ui.Panel("基本信息", null,
            EditorParts.Face(() => _c, Set),
            Ui.Fields(
                Text("姓名", _c.Name, (c, v) => c with { Name = v }, 60), Text("职业", _c.Occupation, (c, v) => c with { Occupation = v }, 60),
                Ui.Field("年龄", Ui.Number(_c.Age, v => Set(_c with { Age = v }), 1)), Text("性别", _c.Gender, (c, v) => c with { Gender = v }, 20),
                Text("住地", _c.Residence, (c, v) => c with { Residence = v }, 100), Text("故乡", _c.Birthplace, (c, v) => c with { Birthplace = v }, 100),
                Text("时代", _c.Era, (c, v) => c with { Era = v }, 30), Text("玩家", _c.PlayerName, (c, v) => c with { PlayerName = v }, 60)));
    }

    private Border Attributes()
    {
        TextBlock Live(Func<string> text, bool big = false)
        {
            var t = big ? Ui.Num(text(), 18, true) : Ui.Muted(text(), 12);
            _updates.Add(() => t.Text = text());
            return t;
        }
        return Ui.Panel("属性", null,
            Ui.Stats(104, [
                .. Attrs.All.Select(k => Ui.StatBox(Rules.Name(k), Ui.Number(_c.Attrs[k], v => Set(_c with { Attrs = _c.Attrs.With(k, v) }), name: Rules.Name(k)), Live(() => Ui.HalfFifth(_c.Attrs[k])))),
                Ui.StatBox("幸运", Ui.Number(_c.Luck, v => Set(_c with { Luck = v }), name: "幸运"), Live(() => Ui.HalfFifth(_c.Luck))),
            ]),
            Ui.Text("当前状态", 14, true),
            Ui.Stats(104,
                Ui.StatBox("生命", Ui.Number(_c.Hp, v => Set(_c with { Hp = v }), name: "生命"), Live(() => $"上限 {_c.Derived.HpMax}")),
                Ui.StatBox("理智", Ui.Number(_c.San, v => Set(_c with { San = v }), name: "理智"), Live(() => $"上限 {_c.SanMax}")),
                Ui.StatBox("魔法", Ui.Number(_c.Mp, v => Set(_c with { Mp = v }), name: "魔法"), Live(() => $"上限 {_c.Derived.MpMax}")),
                Ui.StatBox("移动", Live(() => _c.Derived.Mov.ToString(), true)), Ui.StatBox("体格", Live(() => _c.Derived.Build.ToString(), true)), Ui.StatBox("伤害加值", Live(() => _c.Derived.Db, true))));
    }

    // ---------- 技能 ----------

    private int SkillOf(string name) => _c.Skills.TryGetValue(name, out var v) ? v : Skills.Base(name, _c.Attrs);

    private void SetSkill(string name, int value)
    {
        if (SkillOf(name) == value) return;
        var skills = new Dictionary<string, int>(_c.Skills) { [name] = value };
        if (value == Skills.Base(name, _c.Attrs) && Skills.All.Contains(name)) skills.Remove(name);
        Set(_c with { Skills = skills });
    }

    private void AddSkillRow(string name, int at = -1)
    {
        var label = Ui.Text(name);
        var foot = Ui.Num("", 12);
        foot.MinWidth = 62;
        foot.TextAlignment = TextAlignment.Right;
        var box = Ui.Number(SkillOf(name), v => SetSkill(name, v), name: name);
        void Update()
        {
            var v = SkillOf(name);
            foot.Text = Ui.HalfFifth(v);
            label.FontWeight = _c.Skills.ContainsKey(name) ? FontWeights.SemiBold : FontWeights.Normal;
            // 属性改变会带动闪避、母语等初始值；正在输入的格子不去打扰
            if (!box.IsKeyboardFocusWithin && box.Text != v.ToString()) box.Text = v.ToString();
        }
        _updates.Add(Update);
        Update();
        var row = Ui.Box(Ui.Row(label.Grow(90), box, foot), "Panel2", null, 10, 4);
        row.Tag = name;
        _skills.Children.Insert(at < 0 ? _skills.Children.Count : at, row);
    }

    private Border SkillPanel()
    {
        foreach (var n in Skills.All.Concat(_c.Skills.Keys).Distinct().Order(Zh)) AddSkillRow(n);
        var filter = Ui.Input("", v =>
        {
            foreach (FrameworkElement row in _skills.Children) row.Visibility = ((string)row.Tag).Contains(v.Trim()) ? Visibility.Visible : Visibility.Collapsed;
        }, "查找技能").Name("查找技能");
        filter.Width = 180;
        var extra = Ui.Input("", _ => { }, "添加专精，如 技艺:摄影", 40).Name("添加技能");
        return Ui.Panel("技能", filter, _skills, Ui.Row(extra.Grow(200), Ui.Btn("添加", () =>
        {
            var name = Skills.Normalize(extra.Text);
            if (name.Length == 0) return;
            if (!_skills.Children.Cast<FrameworkElement>().Any(r => (string)r.Tag == name))
            {
                Set(_c with { Skills = new(_c.Skills) { [name] = SkillOf(name) } });
                AddSkillRow(name, 0);
            }
            extra.Text = "";
        })));
    }
}

internal static class PanelExtensions
{
    public static T With<T>(this T p, params IEnumerable<UIElement> children) where T : Panel
    {
        foreach (var c in children) p.Children.Add(c);
        return p;
    }
}
