using AiCoc.Core.Net;

namespace AiCoc.Core.Engine;

/// <summary>物品的增减、转交和整理，各规则通用。</summary>
public static partial class Actions
{
    /// <summary>按物品名增减，返回新的补丁和说明。找不到要移除的物品时抛出。</summary>
    private static (StatusPatch Set, List<string> Notes) ChangeItems(Status st, StatusPatch set, string[] add, string[] del)
    {
        var notes = new List<string>();
        if (add.Length + del.Length == 0) return (set, notes);
        var (list, removed) = Backpack.Remove(st.Held, del);
        list = Backpack.Add(list, add);
        if (add.Length > 0) notes.Add($"获得：{string.Join('、', add)}");
        if (removed.Count > 0) notes.Add($"失去：{string.Join('、', removed)}");
        return (set.Carrying(st, list), notes);
    }

    /// <summary>不在跑团时整理角色卡上的物品，规则与局内相同。</summary>
    public static Character MoveOnCard(Character card, ItemMsg m)
    {
        const string id = "card";
        List<GameEvent> log = [];
        GameState State() => GameLog.Replay([new Seat { Id = id, Name = card.Name, Character = card }], log);
        Task Emit(IReadOnlyList<GameEvent> items)
        {
            log.AddRange(items);
            return Task.CompletedTask;
        }
        // 全程没有真正的等待，出错时直接抛出
        MoveItem(new() { System = card.System, State = State, Emit = Emit, Update = build => Emit(build(State())), Rng = Dice.Crypto, LookupModule = _ => "", LookupLore = _ => "" }, new(m.ToArgs(id))).GetAwaiter().GetResult();
        var s = State().Status[id];
        return card with { Items = s.Items, Bag = s.Bag };
    }

    private static string Names(IEnumerable<BagItem> list) => string.Join('、', list.Select(Backpack.Format));

    /// <summary>
    /// 使用、丢弃、转交、存取公共物品、装备和放进容器。
    /// 全部在写入时按最新状态计算，几个人同时操作也不会多出或丢失物品。
    /// </summary>
    private static async Task<string> MoveItem(ActionContext ctx, Args a)
    {
        var who = FindSeat(ctx.State(), a.Str(a.Has("character") ? "character" : "investigator"));
        var action = a.Choice("action", "", "use", "drop", "give", "stash", "take", "equip", "unequip", "store", "add", "edit", "discard");
        var text = a.Str("item");
        int? count = a.Has("count") ? a.Int("count", 1, Backpack.MaxCount) : null;
        var to = action == "give" ? FindSeat(ctx.State(), a.Str("to")) : null;
        if (to?.Id == who.Id) throw new CocException("不能转交给自己");
        var secret = a.Bool("secret");
        var (box, me, result) = (a.Str("container", ""), who.DisplayName, "");

        await ctx.Update(s =>
        {
            if (!s.Status.TryGetValue(who.Id, out var st)) throw new CocException($"{me}已经离场");
            var mine = st.Held;
            // 公共物品的清单人人看得到，分头时改动会让另一组知道这边的事
            if (s.Split is not null && action is "stash" or "take" or "discard") throw new CocException("分头行动时不能动公共物品，会合后再整理");
            GameEvent Mine(List<BagItem> list, string note) => Change(who, new StatusPatch().Carrying(st, list), note);
            switch (action)
            {
                case "use":
                {
                    var x = Backpack.Find(mine, text);
                    if (Backpack.KindOf(ctx.System, x) != BagKind.Consumable)
                    {
                        result = $"{me}使用了{x.Name}";
                        return [Change(who, new(), $"使用 {x.Name}")];
                    }
                    var (rest, taken) = Backpack.Take(mine, x.Id, count ?? 1);
                    var left = x.Count - taken[0].Count;
                    result = $"{me}使用了{Names(taken)}，{(left > 0 ? $"还剩 {left}" : "已经用完")}";
                    return [Mine(rest, $"使用 {Names(taken)}（{(left > 0 ? $"剩 {left}" : "已用完")}）")];
                }
                case "drop":
                {
                    var (rest, taken) = Backpack.Take(mine, Backpack.Find(mine, text).Id, count);
                    result = $"{me}丢下了{Names(taken)}";
                    return [Mine(rest, $"丢弃 {Names(taken)}")];
                }
                case "give":
                {
                    if (!s.Status.TryGetValue(to!.Id, out var other)) throw new CocException($"{to.DisplayName}已经离场");
                    if (!s.Together(who.Id, to.Id)) throw new CocException($"{to.DisplayName}不在这里，会合后才能转交");
                    var (rest, taken) = Backpack.Take(mine, Backpack.Find(mine, text).Id, count);
                    var theirs = Backpack.Put(other.Held, taken);
                    var vis = secret ? Visibility.For(who.Id, to.Id) : Visibility.Public;
                    result = $"{me}把{Names(taken)}交给了{to.DisplayName}";
                    return
                    [
                        Mine(rest, $"把 {Names(taken)} 交给{to.DisplayName}") with { Vis = vis },
                        Change(to, new StatusPatch().Carrying(other, theirs), "") with { Vis = vis },
                    ];
                }
                case "stash":
                {
                    var (rest, taken) = Backpack.Take(mine, Backpack.Find(mine, text).Id, count);
                    result = $"{me}把{Names(taken)}放进了公共物品";
                    return [Mine(rest, ""), new StashEvent(Backpack.Put(s.Stash, taken), $"{me}放入 {Names(taken)}")];
                }
                case "take":
                {
                    var (rest, taken) = Backpack.Take(s.Stash, Backpack.Find(s.Stash, text).Id, count);
                    result = $"{me}从公共物品里取走了{Names(taken)}";
                    return [Mine(Backpack.Put(mine, taken), ""), new StashEvent(rest, $"{me}取走 {Names(taken)}")];
                }
                case "discard":
                {
                    var (rest, taken) = Backpack.Take(s.Stash, Backpack.Find(s.Stash, text).Id, count);
                    result = $"公共物品里的{Names(taken)}已移除";
                    return [new StashEvent(rest, $"移除 {Names(taken)}")];
                }
                case "equip" or "unequip":
                {
                    var on = action == "equip";
                    var x = Backpack.Find(mine, text);
                    result = $"{me}{(on ? "装备了" : "收起了")}{x.Name}";
                    if (x.Equipped == on) return [];
                    // 装备中的东西总是拿在外面
                    return [Mine([.. mine.Select(y => y.Id == x.Id ? y with { Equipped = on, Inside = on ? null : y.Inside } : y)], $"{(on ? "装备" : "收起")} {x.Name}")];
                }
                case "store":
                {
                    var x = Backpack.Find(mine, text);
                    var into = box.Length > 0 ? Backpack.Find(mine, box) : null;
                    result = into is null ? $"{me}取出了{x.Name}" : $"{me}把{x.Name}放进了{into.Name}";
                    return [Mine(Backpack.Store(ctx.System, mine, x.Id, into?.Id, count), "")];
                }
                case "add":
                    result = $"{me}获得{text}";
                    return [Mine(Backpack.Add(mine, [count is { } n ? $"{text}×{n}" : text]), $"获得：{(count is > 1 ? $"{text}×{count}" : text)}")];
                default:
                {
                    var x = mine.Find(y => y.Id == text) ?? throw new CocException("这件物品已经不在背包里了");
                    var next = x with
                    {
                        Name = a.Str("name", x.Name).Trim(), Count = count ?? x.Count,
                        Kind = Enum.TryParse<BagKind>(a.Str("kind", x.Kind.ToString()), true, out var kind) ? kind : throw new CocException("没有这种物品分类"),
                        Note = a.Str("note", x.Note ?? "").Trim() is { Length: > 0 } note ? note : null,
                        Weight = a.Number("weight", x.Weight), Capacity = a.Number("capacity", x.Capacity), Container = a.Bool("is_container", x.Container),
                    };
                    if (next.Container) next = next with { Inside = null };
                    if (!Backpack.Valid(next)) throw new CocException("物品的名称、数量、重量或说明不合要求");
                    result = $"已修改{next.Name}";
                    List<BagItem> list = [.. mine.Select(y => y.Id == x.Id ? next : !next.Container && y.Inside == x.Id ? y with { Inside = null } : y)];
                    var changed = x.Name != next.Name || x.Count != next.Count;
                    return [Mine(list, changed ? $"（手动修正）{Backpack.Format(x)} 改为 {Backpack.Format(next)}" : "")];
                }
            }
        });
        return result;
    }
}
