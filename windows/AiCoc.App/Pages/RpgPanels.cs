using AiCoc.Core.Engine;
using AiCoc.Core.Net;

namespace AiCoc.App.Pages;

/// <summary>COC 以外规则的角色栏内容，由 SheetPanel 调用。</summary>
internal static class RpgSheetView
{
    private static UiButton Row(string name, string foot, string value, Action run)
    {
        var b = Ui.Btn("", run, Look.Transparent).Name($"{name} {value}");
        b.HorizontalAlignment = HorizontalAlignment.Stretch;
        b.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        b.Padding = new(8, 4, 8, 4);
        b.Content = Ui.Row(Ui.Text(name).Grow(80), foot.Length > 0 ? Ui.Muted(foot, 12) : null, Ui.Num(value, 14, true));
        return b;
    }

    /// <summary>主动检定前的选择：D&amp;D 选优势劣势，赛博朋克选花费幸运，通用规则选骰子。</summary>
    private static string _dice = "1D20";
    private static bool _low;
    private static async Task Ask(Table t, Seat seat, string name)
    {
        var s = seat.Character!.System;
        var extra = new CheckExtra();
        var luck = t.View.State.Status[seat.Id].Luck;
        var (dice, low) = t.DefaultCheck is { Dice: { } d } c ? (d, c.Low) : (_dice, _low);
        UIElement? option = s switch
        {
            RuleSystem.Dnd5e => Ui.Segments([new("0", "普通"), new("1", "优势"), new("-1", "劣势")], "0", v => extra = extra with { Advantage = int.Parse(v) }),
            RuleSystem.Cpred => luck > 0 ? Ui.Field($"花费幸运（剩余 {luck}）", Ui.Number(0, v => extra = extra with { Luck = v }, 0, Math.Min(10, luck))) : null,
            _ => Ui.Col(10, Ui.Field("检定骰", Ui.Input(dice, v => dice = v, max: 40)), Ui.Segments([new("0", "掷高"), new("1", "掷低于数值")], low ? "1" : "0", v => low = v == "1")),
        };
        var go = false;
        await Shell.Current.Dialog($"{name}检定", Ui.Col(14, option, Ui.Muted("通常由 KP 要求检定，主动检定的结果 KP 也会看到。")), "发起检定", () =>
        {
            if (s == RuleSystem.Custom)
            {
                Dice.Range(dice);
                if (t.DefaultCheck is null) (_dice, _low) = (dice, low);
                extra = extra with { Dice = dice, Low = low };
            }
            go = true;
            return Task.CompletedTask;
        }, 420, "取消");
        if (go) await t.Check(seat.Id, name, extra);
    }

    public static void Top(VStack into, Table t, Seat seat, Status st)
    {
        var c = seat.Character!;
        var (r, state) = (c.Rpg!, st.Rpg ?? new());
        void Run(string name) => _ = Ui.Attempt(() => Ask(t, seat, name));
        UIElement Stat(string k)
        {
            var v = r.Stats[k];
            var b = Ui.Btn("", () => Run(k)).Name($"{k} {v}");
            b.HorizontalAlignment = HorizontalAlignment.Stretch;
            b.Padding = new(4, 6, 4, 6);
            var body = Ui.Col(0, Ui.Text(k, 12), Ui.Num(v.ToString(), 17, true), c.System == RuleSystem.Dnd5e ? Ui.Muted(RpgRules.Signed(RpgRules.Mod(v)), 11) : null);
            foreach (TextBlock x in body.Children) x.TextAlignment = TextAlignment.Center;
            b.Content = body;
            return b;
        }
        UIElement Box(string label, string value, string foot) => Ui.StatBox(label, Ui.Num(value, 17, true), Ui.Muted(foot, 11));
        var flags = Prompts.Flags(st).ToList();
        into.With(
            Ui.Col(0, Ui.Head(c.Name, 18), Ui.Muted(RpgUi.Subtitle(c))),
            new Columns { MinColumn = 74, Spacing = 6 }.With([
                Box("生命", st.Hp.ToString(), state.TempHp > 0 ? $"/ {c.Derived.HpMax}　+{state.TempHp}" : $"/ {c.Derived.HpMax}"),
                .. c.System == RuleSystem.Cpred ? [Box("躯干护甲", RpgRules.ArmorOf(c, st).ToString(), $"/ {r.Armor}"), Box("头部护甲", RpgRules.ArmorOf(c, st, true).ToString(), $"/ {r.HeadArmor}"), Box("幸运", st.Luck.ToString(), $"/ {r.Stats.GetValueOrDefault("幸运")}")]
                    : c.System == RuleSystem.Dnd5e || r.Armor != 0 ? new[] { Box(c.System == RuleSystem.Dnd5e ? "护甲等级" : "护甲", r.Armor.ToString(), " ") } : [],
                .. r.Stats.Keys.Select(Stat),
            ]),
            Ui.Muted(string.Join('\n', new[] { string.Join("　", RpgRules.Summary(c).Where(x => !x.StartsWith("护甲", StringComparison.Ordinal))), string.Join('、', flags) }.Where(x => x.Length > 0))));
        if (r.Resources.Count > 0)
            into.With(new Columns { MinColumn = 120, Spacing = 6 }.With(r.Resources.Select(x => Ui.Box(Ui.Row(Ui.Text(x.Name, 13).Grow(50), Ui.Num($"{state.Resources.GetValueOrDefault(x.Name, x.Cur)}/{x.Max}", 13, true)), "Panel2", null, 10, 4))));
        if (st.Life == LifeState.Dying && c.System is RuleSystem.Dnd5e or RuleSystem.Cpred && t is HostTable h && t.IsKp)
            into.With(Ui.Btn("死亡豁免", () => h.Session.Act("death_save", new() { ["character"] = seat.Id }), Look.Danger, busy: "等待掷骰…"));
    }

    public static void Bottom(VStack into, Table t, Seat seat, Status st, string q)
    {
        var c = seat.Character!;
        var r = c.Rpg!;
        var def = RpgSystem.Of(c.System);
        void Run(string name) => _ = Ui.Attempt(() => Ask(t, seat, name));
        string Show(int n) => c.System == RuleSystem.Dnd5e ? RpgRules.Signed(n) : n.ToString();
        var names = r.Skills.Keys.Concat(c.System == RuleSystem.Dnd5e || q.Length > 0 ? def.Skills.Keys : []).Concat(c.System == RuleSystem.Dnd5e ? def.Stats.Select(k => $"{k}豁免") : []).Distinct().Where(n => n.Contains(q));
        var pins = t.PinnedSkills(c.Id);
        foreach (var x in names.Select(n => RpgRules.Resolve(c, n, st)).OrderBy(x => x.Name.EndsWith("豁免", StringComparison.Ordinal)).ThenByDescending(x => x.Modifier))
        {
            var pinned = pins.Contains(x.Name);
            var pin = Ui.IconBtn(pinned ? Icon.PinOff24 : Icon.Pin24, pinned ? $"取消固定 {x.Name}" : $"固定 {x.Name} 到输入框上方", () => { t.TogglePin(c.Id, x.Name); return Task.CompletedTask; });
            pin.Name($"固定 {x.Name}");
            into.With(Ui.Row(Row(x.Name, c.System == RuleSystem.Custom ? "" : x.Parts, Show(x.Modifier), () => Run(x.Name)).Grow(120), pin));
        }
        if (q.Length > 0) return;
        if (c.System == RuleSystem.Cpred) into.With(Ui.Muted("数值为属性加技能等级。没列出的技能等级为 0，可以搜索。", 12));
        if (c.Weapons.Count > 0)
            into.With(Ui.Col(4, [Ui.Text("武器", 14, true), .. c.Weapons.Select(w => Ui.Col(0, Ui.Text(w.Name), Ui.Muted(string.Join(" · ", new[] { Prompts.WeaponLine(c, w), w.Range }.Where(x => x.Length > 0)), 12)))]));
        into.With(Ui.Col(4, Ui.Text("物品", 14, true), Ui.Text(st.Items.Count > 0 ? string.Join('、', st.Items) : "无")));
        if (r.Features.Length > 0) into.With(Ui.Col(4, Ui.Text("能力与特性", 14, true), Ui.Text(r.Features, 13).Story()));
        if (c.Backstory.Length > 0) into.With(Ui.Col(4, Ui.Text("背景", 14, true), Ui.Text(c.Backstory, 13).Story()));
    }
}
