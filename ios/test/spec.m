// 逐条运行 shared/spec 里的标准用例，保证与 Windows、Android 两端行为一致。
// 用法：AICOC_DATA=数据目录 spec 用例目录
#import "Bag.h"
#import "Battle.h"
#import "Coc.h"
#import "Desk.h"
#import "Events.h"
#import "Fight.h"
#import "Files.h"
#import "Import.h"
#import "Llm.h"
#import "Prompts.h"
#import "Rpg.h"
#import "RuleBook.h"
#import "Update.h"

static NSString *S(id x, NSString *k) { return jstr(x, k); }
static id orNull(id x) { return x ?: [NSNull null]; }
static id shown(OD *t) { return Obj(@"result", t, @"text", TestDescribe(t), nil); }

/// 正在跑的用例文件
static NSString *file;

static id run(NSString *fn, id x, Rng r) {
#define ON(name) if ([fn isEqual:@name])
    ON("thinkingPlan") return ThinkingPlan(x);
    ON("newer") return @(UpdateNewer(S(x, @"a"), S(x, @"b")));
    ON("releaseNotes") return UpdateNotes(x);
    ON("parseRelease") return UpdateParse(x);
    ON("rollDice") return DiceRoll(x, r);
    ON("diceRange") return DiceRange(x);
    ON("rollPercentile") return DicePercentile([x intValue], r);
    ON("judge") {
        NSMutableString *levels = [NSMutableString new], *ok = [NSMutableString new];
        for (int i = 1; i <= 100; i++) {
            BOOL success;
            [levels appendFormat:@"%d", (int)[Levels() indexOfObject:Judge(i, jint(x, @"skill"), S(x, @"difficulty"), &success)]];
            [ok appendString:success ? @"1" : @"0"];
        }
        return Obj(@"levels", levels, @"success", ok, nil);
    }
    ON("check") {
        OD *c = Check(jint(x, @"skill"), S(x, @"difficulty"), jint(x, @"bonus"), r);
        return With(c, @"luckCost", LuckCost(c) < 0 ? nil : @(LuckCost(c)), nil);
    }
    ON("opposed") return Opposed(jint(x[@"a"], @"skill"), S(x[@"a"], @"level"), jint(x[@"b"], @"skill"), S(x[@"b"], @"level"));
    ON("resolveMelee") return ResolveMelee(S(x, @"attack"), S(x, @"defend"), [S(x, @"mode") isEqual:@"dodge"]);
    ON("damageBonus") return DamageBonus(jint(x, @"str"), jint(x, @"siz"));
    ON("derive") return Derive(x[@"attrs"], jint(x, @"age"));
    ON("ageRule") return AgeRule([x intValue]);
    ON("applyAge") return ApplyAge(x[@"attrs"], jint(x, @"age"), x[@"split"], r);
    ON("parseSanLoss") return ParseSanLoss(x);
    ON("sanCheck") return SanCheck(jint(x, @"san"), jint(x, @"dayStartSan"), jint(x, @"lostToday"), S(x, @"loss"), jint(x, @"bonus"), r);
    ON("applyDamage") return ApplyDamage(jint(x, @"hp"), jint(x, @"hpMax"), jbool(x, @"majorWound"), jint(x, @"damage"), jint(x, @"armor"));
    ON("improveSkill") return ImproveSkill([x intValue], r);
    ON("normalizeSkill") {
        NSString *name = SkillNormalize(x);
        OD *a = Obj(@"STR", @50, @"CON", @60, @"SIZ", @65, @"DEX", @55, @"APP", @45, @"INT", @70, @"POW", @60, @"EDU", @70, nil);
        return Obj(@"name", name, @"known", Bool(SkillKnown(name)), @"base", @(SkillBase(name, a)), nil);
    }
    ON("cleanLabel") return CleanLabel(x);
    ON("derivedOf") return DerivedOf(CharacterFrom(x));
    ON("initialStatus") return InitialStatus(CharacterFrom(x));
    ON("resolveValue") return ResolveValue(CharacterFrom(x[@"character"]), S(x, @"name"), nil);
    ON("weaponDamage") return WeaponDamage(CharacterFrom(x[@"character"]), S(x, @"damage"));
    ON("settle") return Settle(CharacterFrom(x[@"character"]), StatusFrom(x[@"status"]), r, jget(x, @"latest") ? CharacterFrom(x[@"latest"]) : nil, jtext(x, @"game"));
    ON("settleState") return SettleState(CharacterFrom(x[@"character"]), StatusFrom(x[@"status"]), jget(x, @"latest") ? CharacterFrom(x[@"latest"]) : nil, jtext(x, @"game"));
    ON("rollAttrs") return RollAttrs(r);
    ON("rollLuck") return @(RollLuck([x intValue], r));
    ON("checkPointBuy") return CheckPointBuy(x);
    ON("autoAgeSplit") return orNull(AutoAgeSplit(x[@"attrs"], jint(x, @"age")));
    ON("occupationInfo") {
        OD *o = OccupationNamed(S(x, @"occupation"));
        return Obj(@"points", @(OccupationPoints(o, x[@"attrs"])), @"interest", @(InterestPoints(x[@"attrs"])), @"text", DescribeOccupation(o), nil);
    }
    ON("checkAllocation") return CheckAllocation(x[@"attrs"], OccupationNamed(S(x, @"occupation")), x[@"allocation"]);
    ON("fitAllocation") {
        OD *f = FitAllocation(x[@"attrs"], OccupationNamed(S(x, @"occupation")), x[@"allocation"]);
        return With(f, @"values", SkillValues(x[@"attrs"], f), nil);
    }
    ON("unmatchedSkills") return UnmatchedSkills(OccupationNamed(S(x, @"occupation")), x[@"skills"]);
    ON("splitChunks") return SplitChunks(x, 700);
    ON("estimateTokens") return @(EstimateTokens(x));
    ON("tokenize") return Tokenize(x);
    ON("search") return Each([[[Bm25 alloc] initWithChunks:SplitChunks(S(x, @"text"), 700)] search:S(x, @"query") limit:jint(x, @"limit")], ^id(OD *h) { return Obj(@"id", h[@"chunk"][@"id"], @"score", h[@"score"], nil); });
    ON("parseTextCard") {
        OD *d = ParseTextCard(x);
        return Obj(@"draft", d, @"review", DraftReview(d), @"character", DraftToCharacter(d), nil);
    }
    ON("parseSheets") return ParseSheets(Each(x, ^id(id s) {
        return Obj(@"name", S(s, @"name"), @"rows", Each(s[@"rows"], ^id(NSArray *row) { return Each(row, ^id(id c) { return [c isKindOfClass:[NSDictionary class]] ? MergedCell() : c; }); }), nil);
    }));
    ON("parseLorebook") return ParseLorebook(x);
    ON("triggerLore") return Each(TriggerLore(ParseLorebook(x[@"book"]), S(x, @"text")), ^id(OD *e) { return e[@"content"]; });
    ON("parseTavernCard") return ParseTavern(x);
    ON("joinPdfLines") return JoinPdfLines(x);
    ON("tidy") return Tidy(x);
    ON("rpgSuggest") return RpgSuggest(S(x, @"system"), S(x, @"class"), S(x, @"origin"), jint(x, @"level"), nil);
    ON("rpgCheck") return RpgCheckSpec(RpgSpecFrom(x));
    ON("rpgFit") return RpgFit(RpgSpecFrom(x));
    ON("rpgBuild") {
        OD *c = RpgBuild(RpgSpecFrom(x));
        return Obj(@"card", c, @"summary", RpgSummary(c), @"sheet", CharacterSheet(c), @"status", InitialStatus(c),
            @"weapons", Each(c[@"weapons"], ^id(OD *w) { return Obj(@"hit", WeaponHit(c, w, nil), @"damage", RpgWeaponDamage(c, w), nil); }), nil);
    }
    ON("rpgLevelUp") {
        OD *u = RpgLevelUp(CharacterFrom(x));
        return Obj(@"hpMax", u[@"card"][@"hpMax"], @"rpg", u[@"card"][@"rpg"], @"note", u[@"note"], nil);
    }
    ON("rpgPointCost") return orNull(PointCost(x));
    ON("rpgRollScores") return RollScores(r);
    ON("rpgCanonical") return RpgCanonical(S(x, @"system"), S(x, @"name"));
#define CARD CharacterFrom(x[@"character"])
#define STATUS (jget(x, @"status") ? StatusFrom(x[@"status"]) : nil)
    ON("rpgResolve") return RpgResolve(CARD, S(x, @"name"), STATUS);
    ON("rpgWeapon") return Obj(@"hit", WeaponHit(CARD, WeaponFrom(x[@"weapon"]), nil), @"damage", RpgWeaponDamage(CARD, WeaponFrom(x[@"weapon"])), nil);
    ON("rpgDoubleDice") return DoubleDice(x);
    ON("rpgD20") return shown(RpgD20(jint(x, @"modifier"), @"加值", jnum(x, @"target"), jint(x, @"mode"), jbool(x, @"attack"), r));
    ON("rpgD10") return shown(RpgD10(jint(x, @"modifier"), @"加值", jnum(x, @"target"), r));
    ON("rpgFree") return shown(RpgFree(S(x, @"dice"), jint(x, @"value"), @"数值", jint(x, @"modifier"), jnum(x, @"target"), jbool(x, @"low"), r));
    ON("rpgHurt") return RpgHurt(CARD, STATUS, jint(x, @"amount"), x[@"options"]);
    ON("rpgHeal") return RpgHeal(CARD, STATUS, jint(x, @"amount"));
    ON("rpgDeathSave") {
        OD *d = RpgDeathSave(CARD, STATUS, r);
        return Obj(@"result", shown(d[@"result"]), @"change", d[@"change"], nil);
    }
    ON("rpgRest") return RpgRest(CARD, STATUS, S(x, @"kind"), jint(x, @"hitDice"), r);
    ON("rpgInitiative") return shown(RpgInitiative(CARD, nil, r));
    ON("rpgText") return RpgParseText(S(x, @"system"), S(x, @"text"), @"text");
    ON("ruleSheet") {
        OD *s = RuleSheetChecked(x[@"sheet"]);
        return Obj(@"sheet", s, @"text", RuleSheetText(s), @"card", RuleSheetNewCard(s, @"新人"), @"filled", RuleSheetFill(s, CARD), nil);
    }
    ON("ruleMap") return ParseRuleMap(x);
    ON("ruleResources") return Obj(@"list", ParseRuleResources(x), @"text", RuleResourceText(ParseRuleResources(x)), nil);
    ON("rulePack") {
        if (!RulePackMatches(x)) Fail(@"不是规则包");
        OD *b = With(RulePackRead(x, @"文件名"), @"createdAt", @0, nil);
        return Obj(@"book", b, @"written", RulePackData(b), nil);
    }
    ON("ruleExcerpt") return RuleExcerpt(BookFrom(Obj(@"id", @"b", @"text", S(x, @"text"), nil)), x[@"topics"], jint(x, @"tokens"));
    ON("ruleSearch") {
        Library *l = [[Library alloc] initWithModule:nil books:Each(x[@"books"], ^id(id b) { return BookFrom(b); })];
        return Obj(@"found", [l searchRules:S(x, @"query") limit:3], @"lore", [l searchLore:S(x, @"query") limit:3], @"outlines", Each(l.rules, ^id(OD *b) { return b[@"outline"]; }), @"dice", jget(l.check, @"dice"), nil);
    }
    ON("replay") {
        GameState *g = Replay(x[@"seats"], VisibleLog(x[@"log"], S(x, @"viewer")));
        return Obj(@"events", g.events, @"seats", g.seats, @"status", g.status, @"scene", g.scene, @"clues", g.clues, @"combat", g.combat, @"summary", g.summary, @"lastSeq", @(g.lastSeq), nil);
    }
    ON("visibleSeqs") return Each(VisibleLog(x[@"log"], S(x, @"viewer")), ^id(OD *e) { return e[@"seq"]; });
    ON("logFor") return LogForDevice(x[@"log"], S(x, @"viewer"), jint(x, @"after"));
    ON("enemyInjury") return EnemyInjury(jint(x, @"hp"), jint(x, @"hpMax"));
    ON("cocDamage") return CocDamage(S(x, @"expr"), S(x, @"db"), jbool(x, @"extreme"), jbool(x, @"impale"), r);
    ON("cocFirearm") return CocFirearm(jint(x, @"skill"), S(x, @"difficulty"), jint(x, @"bonus"), jint(x, @"malfunction"), S(x, @"mode"), jint(x, @"shots"), r);
    ON("rollMadness") return RollMadness(r);
    ON("tickConditions") return TickConditions(x[@"conditions"], x[@"rounds"]);
    if ([fn hasPrefix:@"bag"]) return BagSpec(fn, x, r);
    if ([fn hasPrefix:@"desk"]) return DeskSpec(fn, x, r);
    if ([file isEqual:@"map.json"]) return BattleSpec(fn, x, r);
    [NSException raise:@"Spec" format:@"没有对应的实现"];
    return nil;
}

static BOOL missing(id e) { return !e || e == [NSNull null]; }
/// 返回第一处差异。缺少的字段与 null 视为相同。
static NSString *diff(id want, id got, NSString *path) {
    NSString *wrong = F(@"%@: 应为 %@，实际 %@", path, Cut(JsonString(want), 200), Cut(JsonString(got), 200));
    if (missing(want) && missing(got)) return nil;
    if (missing(want) || missing(got)) return wrong;
    if ([want isKindOfClass:[NSDictionary class]] && [got isKindOfClass:[NSDictionary class]]) {
        for (id k in [[NSSet setWithArray:[want allKeys]] setByAddingObjectsFromArray:[got allKeys]]) {
            NSString *d = diff(want[k], got[k], F(@"%@.%@", path, k));
            if (d) return d;
        }
        return nil;
    }
    if ([want isKindOfClass:[NSArray class]] && [got isKindOfClass:[NSArray class]]) {
        if ([want count] != [got count]) return wrong;
        for (NSUInteger i = 0; i < [want count]; i++) {
            NSString *d = diff(want[i], got[i], F(@"%@[%d]", path, (int)i));
            if (d) return d;
        }
        return nil;
    }
    if ([want isKindOfClass:[NSString class]] || [got isKindOfClass:[NSString class]] || IsBool(want) || IsBool(got)) return IsBool(want) == IsBool(got) && [want isEqual:got] ? nil : wrong;
    if (![want isKindOfClass:[NSNumber class]] || ![got isKindOfClass:[NSNumber class]]) return wrong;
    double a = [want doubleValue], b = [got doubleValue];
    return a == b || (a != floor(a) && fabs(a - b) < 1e-6) ? nil : wrong;
}

static NSString *one(OD *c) {
    NSArray *rolls = jarr(c, @"rolls");
    __block NSUInteger used = 0;
    __block NSString *trouble = nil;
    Rng rng = ^int(int sides) {
        if (used >= rolls.count) { trouble = @"掷骰次数比标准多"; used++; return 1; }
        NSArray *p = rolls[used++];
        if ([p[0] intValue] != sides && !trouble) trouble = F(@"第 %d 次应掷 D%@，实际 D%d", (int)used, p[0], sides);
        return [p[1] intValue];
    };
    id got = nil;
    NSString *error = nil;
    @try {
        got = JsonFrom(F(@"[%@]", [JsonString(run(c[@"fn"], c[@"in"], rng)) replace:@"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}" with:@"<id>"]))[0];
    } @catch (CocError *e) {
        error = e.reason;
    } @catch (NSException *e) {
        return F(@"异常 %@ %@", e.name, e.reason);
    }
    if (trouble) return trouble;
    if (used != rolls.count) return F(@"掷了 %d 次，应为 %d 次", (int)used, (int)rolls.count);
    NSString *want = jtext(c, @"error");
    if (want) return [want isEqual:error] ? nil : F(@"应报错“%@”，实际“%@”", want, error ?: @"未报错");
    return error ? F(@"意外报错：%@", error) : diff(c[@"out"], got, @"$");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *dir = @(argv[1]);
        int bad = 0;
        for (NSString *name in [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
            if (![name.pathExtension isEqual:@"json"]) continue;
            // 行动灵感没有移植到经典版
            if ([name isEqual:@"ideas.json"]) { puts("ideas.json 跳过（经典版没有这项功能）"); continue; }
            file = name;
            NSArray *cases = JsonParseKeepingNull([NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:name]]);
            CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
            int failed = 0;
            for (OD *c in cases) @autoreleasepool {
                NSString *e = one(c);
                if (e && failed++ < 6) printf("  %s %s\n    %s\n", [c[@"fn"] UTF8String], Cut(JsonString(c[@"in"]), 160).UTF8String, e.UTF8String);
            }
            printf("%s %d/%d  %.1fs\n", name.UTF8String, (int)cases.count - failed, (int)cases.count, CFAbsoluteTimeGetCurrent() - t);
            fflush(stdout);
            bad += failed || !cases.count;
        }
        return bad ? 1 : 0;
    }
}
