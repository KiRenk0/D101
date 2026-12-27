using System.Text.Json;
using System.Text.RegularExpressions;
using AiCoc.Core;
using AiCoc.Core.Engine;
using AiCoc.Core.Import;
using Xunit;

namespace AiCoc.Tests;

/// <summary>逐条运行 shared/spec 里的标准用例，保证与 Android 端行为一致。</summary>
public partial class SpecTests
{
    private delegate object? Run(JsonElement input, Rng rng);

    private static T Get<T>(JsonElement e) => e.Deserialize<T>(Json.Options)!;
    private static T Get<T>(JsonElement e, string key) => Get<T>(e.GetProperty(key));
    private static T? Opt<T>(JsonElement e, string key) => e.TryGetProperty(key, out var v) ? Get<T>(v) : default;
    private static int Int(JsonElement e, string key, int fallback = 0) => e.TryGetProperty(key, out var v) ? v.GetInt32() : fallback;
    private static Occupation Occ(JsonElement e) => Chargen.Find(Get<string>(e, "occupation"))!;

    private static readonly Dictionary<string, Run> Runners = new()
    {
        ["thinkingPlan"] = (x, _) => AiCoc.Core.Llm.Thinking.Plan(Get<AiCoc.Core.Llm.LlmProfile>(x)),
        ["newer"] = (x, _) => AiCoc.Core.Net.Updater.Newer(Get<string>(x, "a"), Get<string>(x, "b")),
        ["parseIdeas"] = (x, _) => Prompts.ParseIdeas(x.GetString()!),
        ["releaseNotes"] = (x, _) => AiCoc.Core.Net.Updater.PlainNotes(x.GetString()!),
        ["parseRelease"] = (x, _) => AiCoc.Core.Net.Updater.Parse(x.GetRawText()),
        ["rollDice"] = (x, r) => Dice.Roll(x.GetString()!, r),
        ["diceRange"] = (x, _) => Dice.Range(x.GetString()!),
        ["rollPercentile"] = (x, r) => Dice.Percentile(x.GetInt32(), r),
        ["judge"] = (x, _) =>
        {
            var all = Enumerable.Range(1, 100).Select(n => Rules.Judge(n, Int(x, "skill"), Get<Difficulty>(x, "difficulty"))).ToArray();
            return new { levels = string.Concat(all.Select(j => (int)j.Level)), success = string.Concat(all.Select(j => j.Success ? 1 : 0)) };
        },
        ["check"] = (x, r) =>
        {
            var c = Rules.Check(Int(x, "skill"), Get<Difficulty>(x, "difficulty"), Int(x, "bonus"), r);
            return new { c.Roll, c.Skill, c.Difficulty, c.Target, c.Level, c.Success, LuckCost = Rules.LuckCost(c) };
        },
        ["opposed"] = (x, _) =>
        {
            var (a, b) = (x.GetProperty("a"), x.GetProperty("b"));
            return Rules.Opposed(Int(a, "skill"), Get<Level>(a, "level"), Int(b, "skill"), Get<Level>(b, "level"));
        },
        ["resolveMelee"] = (x, _) => Rules.ResolveMelee(Get<Level>(x, "attack"), Get<Level>(x, "defend"), Get<string>(x, "mode") == "dodge"),
        ["damageBonus"] = (x, _) => Rules.DamageBonus(Int(x, "str"), Int(x, "siz")) is var (db, build) ? new { db, build } : null,
        ["derive"] = (x, _) => Rules.Derive(Get<Attrs>(x, "attrs"), Int(x, "age")),
        ["ageRule"] = (x, _) => Rules.AgeRule(x.GetInt32()),
        ["applyAge"] = (x, r) => Rules.ApplyAge(Get<Attrs>(x, "attrs"), Int(x, "age"), Get<Dictionary<Attr, int>>(x, "split"), r),
        ["parseSanLoss"] = (x, _) => Rules.ParseSanLoss(x.GetString()!),
        ["sanCheck"] = (x, r) => Rules.SanCheck(Int(x, "san"), Int(x, "dayStartSan"), Int(x, "lostToday"), Get<string>(x, "loss"), Int(x, "bonus"), r),
        ["applyDamage"] = (x, _) => Rules.ApplyDamage(Int(x, "hp"), Int(x, "hpMax"), Get<bool>(x, "majorWound"), Int(x, "damage"), Int(x, "armor")),
        ["improveSkill"] = (x, r) => Rules.ImproveSkill(x.GetInt32(), r),
        ["enemyInjury"] = (x, _) => Rules.EnemyInjury(Int(x, "hp"), Int(x, "hpMax")),
        ["cocDamage"] = (x, r) => Rules.CocDamage(Get<string>(x, "expr"), Get<string>(x, "db"), Get<bool>(x, "extreme"), Get<bool>(x, "impale"), r),
        ["cocFirearm"] = (x, r) => Rules.CocFirearm(Int(x, "skill"), Get<Difficulty>(x, "difficulty"), Int(x, "bonus"), Int(x, "malfunction"), Get<string>(x, "mode"), Int(x, "shots"), r),
        ["rollMadness"] = (_, r) => Rules.RollMadness(r),
        ["tickConditions"] = (x, _) => Rules.TickConditions(Get<string[]>(x, "conditions"), Opt<Dictionary<string, int>>(x, "rounds")),

        ["normalizeSkill"] = (x, _) =>
        {
            var name = Skills.Normalize(x.GetString()!);
            var a = new Attrs { STR = 50, CON = 60, SIZ = 65, DEX = 55, APP = 45, INT = 70, POW = 60, EDU = 70 };
            return new { name, known = Skills.IsKnown(name), @base = Skills.Base(name, a) };
        },
        ["cleanLabel"] = (x, _) => Skills.CleanLabel(x.GetString()!),

        ["derivedOf"] = (x, _) => Get<Character>(x).Derived,
        ["initialStatus"] = (x, _) => Status.Initial(Get<Character>(x)),
        ["resolveValue"] = (x, _) => Sheet.Resolve(Get<Character>(x, "character"), Get<string>(x, "name")),
        ["weaponDamage"] = (x, _) => Sheet.WeaponDamage(Get<Character>(x, "character"), Get<string>(x, "damage")),
        ["settle"] = (x, r) => Sheet.Settle(Get<Character>(x, "character"), Get<Status>(x, "status"), r, Opt<Character>(x, "latest"), Opt<string>(x, "game") ?? ""),

        ["settleState"] = (x, _) => Sheet.Settled(Get<Character>(x, "character"), Get<Status>(x, "status"), Opt<Character>(x, "latest"), Opt<string>(x, "game") ?? ""),

        ["bagParse"] = (x, _) => Backpack.Parse(x.GetString()!) is var (name, count) ? new { name, count } : null,
        ["bagOf"] = (x, _) => Backpack.Of(Get<string[]>(x, "items"), Opt<List<BagItem>>(x, "bag")),
        ["bagWrite"] = (x, _) => Backpack.Write(Get<List<BagItem>>(x)) is var (items, bag) ? new { items, bag } : null,
        ["bagAdd"] = (x, _) => Backpack.Add(Get<List<BagItem>>(x, "bag"), Get<string[]>(x, "add")),
        ["bagRemove"] = (x, _) => Backpack.Remove(Get<List<BagItem>>(x, "bag"), Get<string[]>(x, "remove")) is var (list, removed) ? new { list, removed } : null,
        ["bagMove"] = (x, _) =>
        {
            var (from, taken) = Backpack.Take(Get<List<BagItem>>(x, "from"), Get<string>(x, "id"), Opt<int?>(x, "count"));
            return new { from, to = Backpack.Put(Get<List<BagItem>>(x, "to"), taken) };
        },
        ["bagStore"] = (x, _) => Backpack.Store(Get<RuleSystem>(x, "system"), Get<List<BagItem>>(x, "bag"), Get<string>(x, "id"), Opt<string>(x, "box"), Opt<int?>(x, "count")),
        ["bagKnown"] = (x, _) => Backpack.Known(Get<RuleSystem>(x, "system"), Get<string>(x, "name")),
        ["bagLoad"] = (x, _) => Get<Character>(x) is var c ? Backpack.Load(c, c.Held) : null,
        ["bagDescribe"] = (x, _) => Backpack.Describe(Get<List<BagItem>>(x)),
        ["bagMerge"] = (x, _) => Backpack.Merge(Get<List<BagItem>>(x, "latest"), Get<List<BagItem>>(x, "before"), Get<List<BagItem>>(x, "now")),
        ["bagPatch"] = (x, _) => Get<StatusPatch>(x, "set").Apply(Get<Status>(x, "status")),

        ["mapCell"] = (x, _) => AiCoc.Core.Cell.Parse(x.GetString()!) is var c ? new { c.X, c.Y, Name = c.ToString() } : null,
        ["mapDistance"] = (x, _) => MapGrid.Distance(At(x, "a"), At(x, "b"), Int(x, "sizeA", 1), Int(x, "sizeB", 1)),
        ["mapPath"] = (x, _) => Map(x).Path(At(x, "from"), At(x, "to"), Int(x, "size", 1), Set(x, "blocked"), Set(x, "occupied")) is { } p ? new { p.Cost, Cells = Names(p.Cells) } : null,
        ["mapReach"] = (x, _) => Names(Map(x).Reach(At(x, "from"), Int(x, "budget"), Int(x, "size", 1), Set(x, "blocked"), Set(x, "occupied"))),
        ["mapSees"] = (x, _) => Map(x).Sees(At(x, "a"), At(x, "b")),
        ["mapView"] = (x, _) => Names(Map(x).View(At(x, "at"), Int(x, "size", 1), Opt<int?>(x, "range"))),
        ["mapArea"] = (x, _) => Names(Map(x).Area(Get<string>(x, "shape"), At(x, "origin"), Int(x, "length"), x.TryGetProperty("toward", out var t) ? At(x, "toward") : null)),
        ["mapPlan"] = (x, _) => Get<MapPlan>(x).Build(),

        ["deskTable"] = (x, _) => RandomTable.Parse(Get<string>(x, "text"), Get<bool>(x, "deck")) is var t ? new { t.Dice, t.Rows, Text = t.ToText() } : null,
        ["deskDraw"] = (x, r) => RandomTable.Parse(Get<string>(x, "text"), Get<bool>(x, "deck")).Draw(Get<List<string>>(x, "drawn"), r) is var d ? new { d.Text, d.Left, d.Shuffled, Total = d.Roll?.Total } : null,
        ["deskMeet"] = (x, _) => Desk.Meet(Get<Visibility>(x, "a"), Get<Visibility>(x, "b")),
        ["deskState"] = (x, _) => GameLog.Replay([], GameLog.ForDevice(Get<List<GameEvent>>(x, "log"), Get<string>(x, "viewer"))) is var s ? new
        {
            Clocks = s.Clocks.Select(c => $"{c.Clock.Title} {c.Clock.Filled}/{c.Clock.Size}{(c.Vis.IsKp ? " kp" : "")}"),
            Pins = s.Pins.Select(p => p.Pin!.Id), Links = s.Links.Select(l => l.Link!.Id), s.Paused, Vote = s.Vote?.VoteId,
        } : null,
        ["deskKept"] = (x, _) => Desk.Kept(Get<List<GameEvent>>(x, "log"), Int(x, "from")).Select(e => e.Seq),
        ["deskDrawn"] = (x, _) => Desk.Drawn(Get<List<GameEvent>>(x, "log"), Get<string>(x, "table")),
        ["deskLimits"] = (x, _) => Desk.Limits(Get<string>(x, "lines"), Get<string>(x, "veils")),

        ["banterAliases"] = (x, _) => Banter.Aliases(x.GetString()!),
        ["banterCalled"] = (x, _) => Banter.Called([.. Get<List<string[]>>(x, "mates").Select(m => KeyValuePair.Create(m[0], m[1]))], Get<string[]>(x, "said")),
        ["banterWaiting"] = (x, _) => Banter.Waiting(Get<string[]>(x, "mates"), Get<string[]>(x, "speakers"), Int(x, "count")),
        ["banterSilent"] = (x, _) => Banter.Silent(x.GetString()!),
        ["banterQuiet"] = (x, _) => Banter.Quiet(Get<string[]>(x, "speakers"), Get<string[]>(x, "players")),
        ["paceForKp"] = (x, _) => Get<Pace>(x).ForKp(),

        ["memoryRecall"] = (x, _) => Memories.Recall(GameLog.Replay(Get<List<Seat>>(x, "seats"), Get<List<GameEvent>>(x, "log")), Camp(x)).Select(e => new { e.Memory.Id, e.Vis }),
        ["memoryMerge"] = (x, _) => Memories.Merge(Camp(x).Memories, GameLog.Replay(Get<List<Seat>>(x, "seats"), Get<List<GameEvent>>(x, "log"))).Select(Memories.Line),
        ["mapLook"] = (x, _) =>
        {
            var map = Get<BattleMap>(x, "map");
            var s = new MapState { Map = map, Tokens = Get<List<MapToken>>(x, "tokens"), Explored = CellSet.Encode(map.Width, map.Height, _ => false) }.Look();
            var all = Enumerable.Range(0, map.Width * map.Height).Select(i => new AiCoc.Core.Cell(i % map.Width, i / map.Width)).ToList();
            return new { Visible = Names(all.Where(s.IsVisible)), Text = MapRules.Describe(s, true), Public = MapRules.Describe(s.Public(), false) };
        },
        ["boost"] = (x, _) => GameLog.Replay(Get<List<Seat>>(x, "seats"), Get<List<GameEvent>>(x, "log")).Boosts.Values.Select(b => b.Text(id => id, Get<RuleSystem>(x, "system"))),
        ["speechOf"] = (x, _) => Speech.Of(Get<GameEvent>(x, "event"), Get<List<Seat>>(x, "seats")),
        ["speechSplit"] = (x, _) => Speech.Split(Get<string>(x, "text"), Int(x, "max", 120)),
        ["speechPitch"] = (x, _) => Speech.Pitch(x.GetString()!),
        ["journeyClock"] = (x, _) => $"{Journey.Clock(Int(x, "hours"))}，{Journey.Span(Int(x, "hours"))}",
        ["journeyWay"] = (x, _) => Journey.Way(Get<List<RegionRoute>>(x, "routes"), Get<string>(x, "from"), Get<string>(x, "to"))?.Select(w => $"{w.Route.Id}→{w.To}"),
        ["journeyHeal"] = (x, r) => Journey.Heal(Get<Character>(x, "character"), Get<Status>(x, "status"), Int(x, "days"), r) is var (set, note) ? new { Set = set, Note = note } : null,
        ["journeyState"] = (x, _) =>
        {
            var s = GameLog.Replay(Get<List<Seat>>(x, "seats"), Get<List<GameEvent>>(x, "log"));
            var c = Get<AiCoc.Core.Data.Campaign>(x, "campaign");
            var saved = Ledger.Save(c, s);
            return new
            {
                s.Hours, s.Here, Places = s.Places.Select(p => p.Item.Name), Projects = s.Projects.Select(p => $"{p.Name} {p.Done}/{p.Need}"), Free = s.Seats.Where(p => p.Character is not null).Select(p => AiCoc.Core.Engine.Actions.FreeDays(s, p.Id)),
                Recall = Ledger.Recall(s, c), Time = saved.Time, Saved = (saved.Places ?? []).Select(p => p.Id).Concat((saved.Projects ?? []).Select(p => $"{p.Id} {p.Done}")),
            };
        },
        ["ledgerState"] = (x, _) =>
        {
            var s = GameLog.Replay(Get<List<Seat>>(x, "seats"), Get<List<GameEvent>>(x, "log"));
            if (Opt<string>(x, "story") is { } story) s.Story = story;
            var saved = Ledger.Save(Camp(x) with { Consequences = Opt<List<Consequence>>(x, "consequences"), Standings = Opt<List<Standing>>(x, "standings") }, s);
            return new
            {
                Due = s.Consequences.Where(e => Ledger.Due(s, e.Item)).Select(e => e.Item.Id), Lines = s.Standings.Select(e => Ledger.Line(e.Item)).Concat(s.Consequences.Select(e => Ledger.Line(e.Item))),
                Recall = Ledger.Recall(s, Camp(x) with { Consequences = Opt<List<Consequence>>(x, "consequences"), Standings = Opt<List<Standing>>(x, "standings") }).Select(e => new { Id = Ledger.IdOf(e), e.Vis }),
                Saved = (saved.Consequences ?? []).Select(c => $"{c.Id}{(c.Done ? " done" : "")}").Concat((saved.Standings ?? []).Select(c => $"{c.Id} {c.Level}")),
            };
        },
        ["persona"] = (x, _) => Get<Persona>(x).Describe(),
        ["splitScope"] = (x, _) => Party.Scoped(GameLog.Replay(Get<List<Seat>>(x, "seats"), Get<List<GameEvent>>(x, "log")), Get<GameEvent>(x, "event"), Get<string>(x, "by")).Vis,
        ["splitState"] = (x, _) => GameLog.Replay(Get<List<Seat>>(x, "seats"), GameLog.ForDevice(Get<List<GameEvent>>(x, "log"), Get<string>(x, "viewer"))) is var s ? new
        {
            Focus = s.FocusGroup?.Title, Scene = s.Scene?.Title, Now = s.SceneNow?.Title, Together = s.Together("p1", "p2"), Stayed = Party.Stayed(s.Events), Seqs = s.Events.Select(e => e.Seq),
        } : null,
        ["rulingState"] = (x, _) => GameLog.Replay([], GameLog.ForDevice(Get<List<GameEvent>>(x, "log"), Get<string>(x, "viewer"))) is var s ? new
        {
            Rulings = s.Rulings.Select(r => r.RulingId), Notes = s.RulingNotes.Keys, Rules = s.HouseRules.Select(r => r.Text),
            Text = s.Events.Select(e => Prompts.EventText(e, [])),
        } : null,

        ["rollAttrs"] = (_, r) => Chargen.RollAttrs(r),
        ["rollLuck"] = (x, r) => Chargen.RollLuck(x.GetInt32(), r),
        ["checkPointBuy"] = (x, _) => Chargen.CheckPointBuy(Get<Attrs>(x)),
        ["autoAgeSplit"] = (x, _) => Chargen.AutoAgeSplit(Get<Attrs>(x, "attrs"), Int(x, "age")),
        ["occupationInfo"] = (x, _) => new { points = Chargen.OccupationPoints(Occ(x), Get<Attrs>(x, "attrs")), interest = Chargen.InterestPoints(Get<Attrs>(x, "attrs")), text = Chargen.Describe(Occ(x)) },
        ["checkAllocation"] = (x, _) => Chargen.Check(Get<Attrs>(x, "attrs"), Occ(x), Get<Allocation>(x, "allocation")),
        ["fitAllocation"] = (x, _) =>
        {
            var a = Get<Attrs>(x, "attrs");
            var f = Chargen.Fit(a, Occ(x), Get<Allocation>(x, "allocation"));
            return new { f.Occupation, f.Interest, Values = Chargen.SkillValues(a, f) };
        },
        ["unmatchedSkills"] = (x, _) => Chargen.UnmatchedSkills(Occ(x), Get<string[]>(x, "skills")),

        ["splitChunks"] = (x, _) => Retrieval.SplitChunks(x.GetString()!),
        ["estimateTokens"] = (x, _) => Retrieval.EstimateTokens(x.GetString()!),
        ["tokenize"] = (x, _) => Retrieval.Tokenize(x.GetString()!),
        ["search"] = (x, _) => new Bm25(Retrieval.SplitChunks(Get<string>(x, "text"))).Search(Get<string>(x, "query"), Int(x, "limit")).Select(h => new { id = h.Chunk.Id, score = h.Score }),

        ["parseTextCard"] = (x, _) =>
        {
            var d = TextCard.Parse(x.GetString()!);
            return new { Draft = d, Review = Drafts.Review(d), Character = Drafts.ToCharacter(d) };
        },
        ["parseSheets"] = (x, _) => XlsxCard.Parse(x.EnumerateArray().Select(s => new SheetData(Get<string>(s, "name"),
            [.. s.GetProperty("rows").EnumerateArray().Select(r => r.EnumerateArray().Select(Cell).ToList())]))),
        ["parseLorebook"] = (x, _) => Lorebook.Parse(x),
        ["triggerLore"] = (x, _) => Lorebook.Trigger(Lorebook.Parse(x.GetProperty("book")), Get<string>(x, "text")).Select(e => e.Content),
        ["parseTavernCard"] = (x, _) => Tavern.Parse(x),
        ["joinPdfLines"] = (x, _) => Documents.JoinPdfLines(x.GetString()!),
        ["tidy"] = (x, _) => Documents.Tidy(x.GetString()!),

        ["rpgSuggest"] = (x, _) => RpgChargen.Suggest(Get<RuleSystem>(x, "system"), Get<string>(x, "class"), Text(x, "origin"), Int(x, "level")),
        ["rpgCheck"] = (x, _) => RpgChargen.Check(Get<RpgSpec>(x)),
        ["rpgFit"] = (x, _) => RpgChargen.Fit(Get<RpgSpec>(x)),
        ["rpgBuild"] = (x, _) =>
        {
            var c = RpgChargen.Build(Get<RpgSpec>(x));
            return new { Card = c, Summary = RpgRules.Summary(c), Sheet = AiCoc.Core.Engine.Prompts.CharacterSheet(c), Weapons = c.Weapons.Select(w => new { Hit = RpgRules.WeaponHit(c, w), Damage = RpgRules.WeaponDamage(c, w) }), Status = Status.Initial(c) };
        },
        ["rpgLevelUp"] = (x, _) => RpgChargen.LevelUp(Get<Character>(x)) is var (c, note) ? new { c.HpMax, c.Rpg, note } : null,
        ["rpgPointCost"] = (x, _) => RpgChargen.PointCost(Get<int[]>(x)),
        ["rpgRollScores"] = (_, r) => RpgChargen.RollScores(r),
        ["rpgCanonical"] = (x, _) => RpgRules.Canonical(Get<RuleSystem>(x, "system"), Get<string>(x, "name")),
        ["rpgResolve"] = (x, _) => RpgRules.Resolve(Get<Character>(x, "character"), Get<string>(x, "name"), Opt<Status?>(x, "status")),
        ["rpgWeapon"] = (x, _) => new { Hit = RpgRules.WeaponHit(Get<Character>(x, "character"), Get<Weapon>(x, "weapon")), Damage = RpgRules.WeaponDamage(Get<Character>(x, "character"), Get<Weapon>(x, "weapon")) },
        ["rpgDoubleDice"] = (x, _) => RpgRules.DoubleDice(x.GetString()!),
        ["rpgD20"] = (x, r) => Shown(RpgRules.D20(Int(x, "modifier"), "加值", Opt<int?>(x, "target"), Int(x, "mode"), Get<bool>(x, "attack"), r)),
        ["rpgD10"] = (x, r) => Shown(RpgRules.D10(Int(x, "modifier"), "加值", Opt<int?>(x, "target"), r)),
        ["rpgFree"] = (x, r) => Shown(RpgRules.Free(Get<string>(x, "dice"), Int(x, "value"), "数值", Int(x, "modifier"), Opt<int?>(x, "target"), Get<bool>(x, "low"), r)),
        ["rpgHurt"] = (x, _) => RpgRules.Hurt(Get<Character>(x, "character"), Get<Status>(x, "status"), Int(x, "amount"), Get<HurtOptions>(x, "options")),
        ["rpgHeal"] = (x, _) => RpgRules.Heal(Get<Character>(x, "character"), Get<Status>(x, "status"), Int(x, "amount")),
        ["rpgDeathSave"] = (x, r) => RpgRules.DeathSave(Get<Character>(x, "character"), Get<Status>(x, "status"), r) is var (t, c) ? new { Result = Shown(t), Change = c } : null,
        ["rpgRest"] = (x, r) => RpgRules.Rest(Get<Character>(x, "character"), Get<Status>(x, "status"), Get<string>(x, "kind"), Int(x, "hitDice"), r),
        ["rpgInitiative"] = (x, r) => Shown(RpgRules.Initiative(Get<Character>(x, "character"), null, r)),
        ["rpgText"] = (x, _) => RpgText.Parse(Get<RuleSystem>(x, "system"), Get<string>(x, "text")),

        ["ruleSheet"] = (x, _) =>
        {
            var s = Get<RuleSheet>(x, "sheet").Checked();
            return new { Sheet = s, Text = s.ToText(), Card = s.NewCard("新人"), Filled = s.Fill(Get<Character>(x, "character")) };
        },
        ["ruleMap"] = (x, _) => RuleSheet.ParseMap(x.GetString()!),
        ["ruleResources"] = (x, _) => RuleSheet.ParseResources(x.GetString()!) is var r ? new { List = r, Text = RuleSheet.ResourceText(r) } : null,
        ["rulePack"] = (x, _) =>
        {
            if (!RulePack.Is(x)) throw new CocException("不是规则包");
            var b = RulePack.Read(x, "文件名") with { CreatedAt = 0 };
            return new { Book = b, Written = JsonDocument.Parse(RulePack.Write(b)).RootElement };
        },
        ["ruleExcerpt"] = (x, _) => AiLibrary.Excerpt(new() { Id = "b", Text = Get<string>(x, "text") }, Get<string[]>(x, "topics"), Int(x, "tokens")),
        ["ruleSearch"] = (x, _) =>
        {
            var l = new Library(null, Get<List<Book>>(x, "books"));
            return new { Found = l.SearchRules(Get<string>(x, "query"), 3), Lore = l.SearchLore(Get<string>(x, "query"), 3), Outlines = l.Rules.Select(r => r.Outline), l.Check?.Dice };
        },

        ["replay"] = (x, _) =>
        {
            var s = GameLog.Replay(Get<List<Seat>>(x, "seats"), GameLog.Visible(Get<List<GameEvent>>(x, "log"), Get<string>(x, "viewer")));
            return new { s.Events, s.Seats, s.Status, s.Scene, Clues = s.Clues.Cast<GameEvent>(), s.Combat, s.Summary, s.LastSeq };
        },
        ["visibleSeqs"] = (x, _) => GameLog.Visible(Get<List<GameEvent>>(x, "log"), Get<string>(x, "viewer")).Select(e => e.Seq),
        ["logFor"] = (x, _) => GameLog.ForDevice(Get<List<GameEvent>>(x, "log"), Get<string>(x, "viewer"), Int(x, "after")),
    };

    private static AiCoc.Core.Data.Campaign Camp(JsonElement x) => new() { Id = "c", Memories = Opt<List<Memory>>(x, "campaign") };
    private static MapGrid Map(JsonElement x) => new(Get<BattleMap>(x, "map"));
    private static AiCoc.Core.Cell At(JsonElement x, string key) => AiCoc.Core.Cell.Parse(Get<string>(x, key));
    private static HashSet<AiCoc.Core.Cell>? Set(JsonElement x, string key) => Opt<string[]>(x, key)?.Select(AiCoc.Core.Cell.Parse).ToHashSet();
    private static IEnumerable<string> Names(IEnumerable<AiCoc.Core.Cell> cells) => cells.Select(c => c.ToString());
    private static string Text(JsonElement e, string key) => e.TryGetProperty(key, out var v) ? v.GetString()! : "";
    private static object Shown(TestResult r) => new { Result = r, Text = RpgRules.Describe(r) };

    private static object? Cell(JsonElement e) => e.ValueKind switch
    {
        JsonValueKind.Object => SheetData.Merged,
        JsonValueKind.String => e.GetString(),
        JsonValueKind.Number => e.GetDouble(),
        _ => null,
    };

    [Theory]
    [InlineData("dice")]
    [InlineData("rules")]
    [InlineData("skills")]
    [InlineData("character")]
    [InlineData("chargen")]
    [InlineData("retrieval")]
    [InlineData("import")]
    [InlineData("events")]
    [InlineData("desk")]
    [InlineData("banter")]
    [InlineData("rulings")]
    [InlineData("split")]
    [InlineData("memories")]
    [InlineData("world")]
    [InlineData("scene")]
    [InlineData("journey")]
    [InlineData("speech")]
    [InlineData("thinking")]
    [InlineData("update")]
    [InlineData("ideas")]
    [InlineData("rpg")]
    [InlineData("bag")]
    [InlineData("map")]
    public void Matches(string file)
    {
        using var doc = JsonDocument.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "spec", $"{file}.json")));
        var failures = new List<string>();
        var total = 0;
        foreach (var c in doc.RootElement.EnumerateArray())
        {
            total++;
            var fn = c.GetProperty("fn").GetString()!;
            if (RunCase(c, fn) is not { } why) continue;
            var input = c.GetProperty("in").GetRawText();
            failures.Add($"{fn} {input[..Math.Min(160, input.Length)]}\n    {why}");
        }
        Assert.True(total > 0, "没有用例");
        Assert.True(failures.Count == 0, $"{failures.Count}/{total} 条不一致：\n{string.Join('\n', failures.Take(12))}");
    }

    /// <summary>重新生成 rpg.json。只在设置 AICOC_EXPORT_SPEC（项目根目录）时运行，规则本身由 RpgTests 按手算结果验证。</summary>
    [Fact]
    public void ExportsRpgCases()
    {
        if (Environment.GetEnvironmentVariable("AICOC_EXPORT_SPEC") is not { Length: > 0 } root) return;
        var lines = new List<string>();
        foreach (var (fn, input, seed) in RpgCases.All())
        {
            var random = new Random(seed);
            var rolls = new List<int[]>();
            int Rng(int sides)
            {
                rolls.Add([sides, random.Next(sides) + 1]);
                return rolls[^1][1];
            }
            using var x = JsonDocument.Parse(JsonSerializer.Serialize(input, Json.Options));
            var item = new Dictionary<string, object?> { ["fn"] = fn, ["in"] = x.RootElement };
            try
            {
                item["out"] = JsonDocument.Parse(Ids().Replace(JsonSerializer.Serialize(Runners[fn](x.RootElement, Rng), Json.Options), "<id>")).RootElement;
            }
            catch (CocException e)
            {
                item["error"] = e.Message;
            }
            if (rolls.Count > 0) item["rolls"] = rolls;
            lines.Add(JsonSerializer.Serialize(item, Json.Options));
        }
        File.WriteAllText(Path.Combine(root, "shared", "spec", "rpg.json"), $"[\n{string.Join(",\n", lines)}\n]\n");
    }

    private static string? RunCase(JsonElement c, string fn)
    {
        if (!Runners.TryGetValue(fn, out var run)) return "没有对应的实现";
        var rolls = c.TryGetProperty("rolls", out var rs) ? rs.EnumerateArray().Select(r => (Sides: r[0].GetInt32(), Value: r[1].GetInt32())).ToArray() : [];
        var used = 0;
        int Rng(int sides)
        {
            if (used >= rolls.Length) throw new InvalidOperationException("掷骰次数比标准多");
            var r = rolls[used++];
            return r.Sides == sides ? r.Value : throw new InvalidOperationException($"第 {used} 次应掷 D{r.Sides}，实际 D{sides}");
        }
        string? error = null;
        JsonElement actual = default;
        try
        {
            var json = JsonSerializer.Serialize(run(c.GetProperty("in"), Rng), Json.Options);
            actual = JsonDocument.Parse(Ids().Replace(json, "<id>")).RootElement;
        }
        catch (CocException e)
        {
            error = e.Message;
        }
        catch (Exception e)
        {
            return $"异常 {e.GetType().Name}: {e.Message}";
        }
        if (used != rolls.Length) return $"掷了 {used} 次，应为 {rolls.Length} 次";
        if (c.TryGetProperty("error", out var want)) return error == want.GetString() ? null : $"应报错“{want}”，实际“{error ?? "未报错"}”";
        return error is not null ? $"意外报错：{error}" : Diff(c.TryGetProperty("out", out var o) ? o : default, actual, "$");
    }

    [GeneratedRegex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")] private static partial Regex Ids();

    private static bool Missing(JsonElement e) => e.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined;

    /// <summary>返回第一处差异。缺少的字段与 null 视为相同。</summary>
    private static string? Diff(JsonElement want, JsonElement got, string path)
    {
        if (Missing(want) && Missing(got)) return null;
        if (want.ValueKind != got.ValueKind) return $"{path}: 应为 {Show(want)}，实际 {Show(got)}";
        switch (want.ValueKind)
        {
            case JsonValueKind.Object:
                foreach (var key in want.EnumerateObject().Select(p => p.Name).Union(got.EnumerateObject().Select(p => p.Name)))
                {
                    want.TryGetProperty(key, out var a);
                    got.TryGetProperty(key, out var b);
                    if (Diff(a, b, $"{path}.{key}") is { } d) return d;
                }
                return null;
            case JsonValueKind.Array:
                if (want.GetArrayLength() != got.GetArrayLength()) return $"{path}: 长度应为 {want.GetArrayLength()}，实际 {got.GetArrayLength()}；{Show(want)} / {Show(got)}";
                for (var i = 0; i < want.GetArrayLength(); i++)
                    if (Diff(want[i], got[i], $"{path}[{i}]") is { } d) return d;
                return null;
            case JsonValueKind.Number:
                double x = want.GetDouble(), y = got.GetDouble();
                return x == y || (x % 1 != 0 && Math.Abs(x - y) < 1e-6) ? null : $"{path}: 应为 {x}，实际 {y}";
            case JsonValueKind.String:
                return want.GetString() == got.GetString() ? null : $"{path}: 应为 {Show(want)}，实际 {Show(got)}";
            default:
                return null;
        }
    }

    private static string Show(JsonElement e) => e.ValueKind == JsonValueKind.Undefined ? "（无）" : e.GetRawText() is { Length: > 200 } s ? s[..200] + "…" : e.GetRawText();
}
