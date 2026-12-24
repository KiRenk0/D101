#import "Import.h"
#import "Coc.h"
#import "Files.h"
#import "RuleBook.h"

// ---------- 草稿 ----------

OD *NewDraft(NSString *source) {
    return Obj(@"source", source, @"attrs", [OD new], @"skills", [OD new], @"weapons", [NSMutableArray new], @"items", [NSMutableArray new], @"backstory", @"", @"warnings", [NSMutableArray new], nil);
}
NSArray *MissingAttrs(NSDictionary *d) { return Where(Attrs(), ^BOOL(NSString *k) { return !d[@"attrs"][k]; }); }

static NSString *textField(NSString *label) {
    OD *t = RuleTables()[@"textFields"];
    return t[label.uppercaseString] ?: t[label];
}
/// 已有内容时不覆盖
static void setText(OD *d, NSString *field, NSString *value) { if (!d[field]) d[field] = value; }

/// {key, attr, loose}。attr 为空表示是状态值；loose 是灵感、知识等派生写法，不覆盖明确写出的属性
static OD *slotOf(NSString *label) {
    NSString *s = CleanLabel(label), *vital = RuleTables()[@"vitals"][s.uppercaseString];
    if (vital) return Obj(@"key", vital, nil);
    NSString *a = SkillAttr(s);
    if (!a) return nil;
    if ([a isEqual:@"LUCK"]) return Obj(@"key", @"luck", nil);
    if ([a isEqual:@"SAN"]) return Obj(@"key", @"san", nil);
    return Obj(@"key", a, @"attr", a, @"loose", Bool([s matches:@"(?i)灵感|知识|idea|know"]), nil);
}

/// 写入一个“名称 + 数值”。返回 NO 表示不认识这个名称。
static BOOL putValue(OD *d, NSString *label, int value, BOOL acceptUnknown) {
    OD *slot = slotOf(label);
    NSString *attr = slot[@"attr"];
    if (attr) {
        if (!jbool(slot, @"loose") || !d[@"attrs"][attr]) d[@"attrs"][attr] = @(value);
        return YES;
    }
    if ([@[@"hp", @"mp", @"san", @"luck", @"age"] containsObject:slot[@"key"] ?: @""]) {
        d[slot[@"key"]] = @(value);
        return YES;
    }
    NSString *name = SkillNormalize(CleanLabel(label));
    if (!SkillKnown(name) && !acceptUnknown) return NO;
    d[@"skills"][name] = @(value);
    return YES;
}

BOOL DraftPut(OD *d, NSString *label, int value, BOOL acceptUnknown) { return putValue(d, label, value, acceptUnknown); }

OD *DraftToCharacter(NSDictionary *d) {
    int (^clamp)(int) = ^int(int n) { return Clamp(n, 0, 999); };
    OD *attrs = [OD new], *skills = [OD new], *given = d[@"skills"];
    for (NSString *k in Attrs()) attrs[k] = @(clamp(jintOr(d[@"attrs"], k, 50)));
    for (NSString *k in given) {
        int v = clamp(jint(given, k));
        if (v != SkillBase(k, attrs)) skills[k] = @(v);
    }
    int age = jint(d, @"age");
    NSString *name = Cut(jstr(d, @"name").trimmed, 60);
    OD *c = CharacterCreate(name.length ? name : @"未命名调查员", attrs, age >= 1 ? clamp(age) : 25, skills);
    NSNumber *(^num)(NSString *) = ^NSNumber *(NSString *k) { return jnum(d, k) ? @(clamp(jint(d, k))) : nil; };
    return CharacterFrom(With(c, @"source", d[@"source"], @"playerName", Cut(jstr(d, @"playerName"), 60), @"occupation", Cut(jstr(d, @"occupation"), 60), @"gender", Cut(jstr(d, @"gender"), 20),
        @"residence", Cut(jstr(d, @"residence"), 100), @"birthplace", Cut(jstr(d, @"birthplace"), 100), @"weapons", Take(d[@"weapons"], 30),
        @"items", Each(Take(d[@"items"], 100), ^id(NSString *s) { return Cut(s, 200); }), @"cash", Cut(jstr(d, @"cash"), 200), @"backstory", Cut(jstr(d, @"backstory"), 20000), @"avatar", jtext(d, @"avatar"),
        @"luck", num(@"luck") ?: c[@"luck"], @"hpMax", num(@"hpMax"), @"mpMax", num(@"mpMax"), @"hp", num(@"hp") ?: num(@"hpMax") ?: c[@"hp"], @"mp", num(@"mp") ?: num(@"mpMax") ?: c[@"mp"],
        @"san", num(@"san") ?: c[@"san"], nil));
}

NSArray *DraftReview(NSDictionary *d) {
    NSMutableArray *a = [d[@"warnings"] mutableCopy];
    NSArray *missing = MissingAttrs(d);
    if (missing.count) [a addObject:F(@"未识别到属性：%@（暂按 50 处理）", Join(Each(missing, ^id(NSString *k) { return AttrName(k); }), @"、"))];
    if (!d[@"luck"]) [a addObject:@"未识别到幸运（暂按 50 处理）"];
    if (!jtext(d, @"name")) [a addObject:@"未识别到姓名"];
    for (NSString *k in Attrs()) {
        int v = jint(d[@"attrs"], k);
        if (v >= 1 && v <= 18) [a addObject:F(@"%@为 %d，可能是第六版数值（第七版需 ×5）", AttrName(k), v)];
        else if (v > 99) [a addObject:F(@"%@为 %d，超出常人范围", AttrName(k), v)];
    }
    if (![d[@"skills"] count]) [a addObject:@"未识别到技能"];
    return a;
}

// ---------- 文字卡 ----------

#define NAME @"[A-Za-z一-鿿][A-Za-z一-鿿:()/·\\x26]*?"

/// 解析“.st 力量50敏捷60”以及“力量：50”这类文字卡
OD *ParseTextCard(NSString *input) {
    OD *d = NewDraft(@"text");
    NSString *text = [[HalfWidth(input) swap:@"\r\n" to:@"\n"] swap:@"\r" to:@"\n"];
    NSString *(^cutOut)(NSString *, NSString *) = ^NSString *(NSString *s, NSString *part) {
        NSRange r = [s rangeOfString:part options:NSLiteralSearch];
        return [s stringByReplacingCharactersInRange:r withString:@"\n"];
    };
    // .st 名字--力量50…
    NSArray *command = [text groups:@"(?i)(?:\\A|\\n)" SP @"*[.。/]" SP @"*(?:st|dst|人物卡录入)" SP @"*"];
    if (command) {
        text = cutOut(text, command[0]);
        // 去掉的部分换成一个换行，后面的内容仍从行首开始
        NSArray *m = [text groups:@"(?:\\A|\\n)" SP @"*([^\\n0-9]{1,20}?)--(?=[^" WS @"])"];
        if (m) {
            d[@"name"] = [m[1] trimmed];
            text = cutOut(text, m[0]);
        }
    }
    // 文字字段与背景段落
    NSMutableArray *story = [NSMutableArray new], *rest = [NSMutableArray new];
    BOOL inStory = NO;
    for (NSString *line in [text split:@"\n"]) {
        NSString *head = [line replace:@"\\A[" WS @"#*\\-【\\[]+" with:@""];
        NSString *title = First(RuleTables()[@"storyFields"], ^BOOL(NSString *t) { return [head hasPrefix:t]; });
        if (title) {
            inStory = YES;
            [story addObject:F(@"【%@】%@", title, [[head substringFromIndex:title.length] replace:@"\\A[" WS @"*】\\]:]+" with:@""].trimmed)];
            continue;
        }
        if (inStory) {
            BOOL data = [line finds:NAME SP @"*[:=]?" SP @"*[0-9]{1,3}(?![0-9])"] && [line finds:@"(?i)力量|体质|敏捷|技能|STR|CON|DEX"];
            if (!data && ![line finds:@"\\A" SP @"*#"]) {
                if (!line.blank) [story addObject:line.trimmed];
                continue;
            }
            inStory = NO;
        }
        NSString *left = line;
        for (NSArray *m in [line allGroups:@"([A-Za-z一-鿿]{2,5})" SP @"*[:=]" SP @"*([^" WS @",;|，；、。]+)"]) {
            NSString *field = textField(m[1]);
            if (!field || [m[2] matches:@"[0-9]+"]) continue;
            setText(d, field, [m[2] trimEnd:@"*"]);
            NSRange r = [left rangeOfString:m[0] options:NSLiteralSearch];
            if (r.location != NSNotFound) left = [left stringByReplacingCharactersInRange:r withString:@" "];
        }
        [rest addObject:left];
    }
    d[@"backstory"] = Join(story, @"\n");

    NSMutableOrderedSet *unknown = [NSMutableOrderedSet new];
    // 伤害表达式里的 D6、DB 不是技能
    NSString *body = [Join(rest, @"\n") replace:@"[0-9]*" SP @"*[dD]" SP @"*[0-9]+" with:@" "];
    for (NSArray *m in [body allGroups:@"(" NAME @")" SP @"*[:=]?" SP @"*([0-9]{1,3})(?![0-9])"]) if (!putValue(d, m[1], [m[2] intValue], command != nil)) [unknown addObject:m[1]];
    // “HP 11/12”：后一个数是上限
    NSArray *hp = [body groups:@"(?i)(?:HP|生命值?|体力值?)" SP @"*[:=]?" SP @"*[0-9]+" SP @"*/" SP @"*([0-9]{1,6})"], *mp = [body groups:@"(?i)(?:MP|魔法值?)" SP @"*[:=]?" SP @"*[0-9]+" SP @"*/" SP @"*([0-9]{1,6})"];
    if (hp) d[@"hpMax"] = @([hp[1] intValue]);
    if (mp) d[@"mpMax"] = @([mp[1] intValue]);
    if (unknown.count) [d[@"warnings"] addObject:F(@"有些名称不认识，已忽略：%@", Join(Take(unknown.array, 12), @"、"))];
    return d;
}

// ---------- 表格卡 ----------

static const int MAX_ROWS = 400, MAX_COLS = 120;

id MergedCell(void) {
    static id m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [NSObject new]; });
    return m;
}

static id plain(NSString *s) {
    if ([s matches:SP @"*-?[0-9]+(\\.[0-9]+)?" SP @"*"]) return @(s.trimmed.doubleValue);
    NSString *t = s.trimmed;
    return t.length ? t : [NSNull null];
}
static int column(NSString *s, int *row) {
    NSArray *m = [s fullGroups:@"([A-Z]{1,3})([0-9]{1,7})"];
    if (!m) return 0;
    int col = 0;
    for (NSUInteger i = 0; i < [m[1] length]; i++) col = col * 26 + [m[1] characterAtIndex:i] - 'A' + 1;
    *row = [m[2] intValue];
    return col;
}

static NSArray *readSheet(NSData *xml, NSArray *shared) {
    NSMutableDictionary *cells = [NSMutableDictionary new];
    __block int maxRow = 0, maxCol = 0, row = 0, col = 0;
    __block NSString *type = @"", *value = nil;
    __block BOOL phonetic = NO;
    NSMutableString *inside = [NSMutableString new];
    void (^put)(int, int, id) = ^(int r, int c, id v) {
        if (r > MAX_ROWS || c > MAX_COLS) return;
        cells[@(r * 1000 + c)] = v;
        maxRow = MAX(maxRow, r);
        maxCol = MAX(maxCol, c);
    };
    BOOL ok = WalkXml(xml, ^(NSString *name, NSDictionary *a, NSMutableString *text) {
        if ([name isEqual:@"c"]) {
            int r = 0;
            col = column(a[@"r"] ?: @"", &r);
            row = r;
            type = a[@"t"] ?: @"";
            value = nil;
            [inside setString:@""];
        } else if ([name isEqual:@"rPh"]) phonetic = YES;
        else if ([name isEqual:@"v"] || [name isEqual:@"t"]) [text setString:@""];
        else if ([name isEqual:@"mergeCell"]) {
            NSArray *p = [a[@"ref"] ?: @"" split:@":"];
            if (p.count != 2) return;
            int r1 = 0, r2 = 0, c1 = column(p[0], &r1), c2 = column(p[1], &r2);
            if (!c1 || !c2) return;
            for (int r = r1; r <= MIN(r2, MAX_ROWS); r++) for (int c = c1; c <= MIN(c2, MAX_COLS); c++) if (r != r1 || c != c1) put(r, c, MergedCell());
        }
    }, ^(NSString *name, NSMutableString *text) {
        if ([name isEqual:@"v"]) value = [text copy];
        else if ([name isEqual:@"rPh"]) phonetic = NO;
        else if ([name isEqual:@"t"]) { if (!phonetic) [inside appendString:text]; }
        else if ([name isEqual:@"c"] && col) {
            // 公式取缓存值；错误值、布尔值视为空
            id v = [NSNull null];
            if ([type isEqual:@"s"]) {
                NSUInteger i = value.trimmed.length ? (NSUInteger)value.intValue : NSNotFound;
                if (i < shared.count) v = plain(shared[i]);
            } else if ([type isEqual:@"inlineStr"]) v = plain(inside);
            else if ([type isEqual:@"str"]) v = plain(value ?: @"");
            else if (!type.length || [type isEqual:@"n"]) { if ([value matches:SP @"*[-+0-9.eE]+" SP @"*"]) v = @(value.trimmed.doubleValue); }
            put(row, col, v);
        }
    });
    if (!ok) return nil;
    NSMutableArray *rows = [NSMutableArray new];
    for (int r = 1; r <= maxRow; r++) {
        NSMutableArray *line = [NSMutableArray new];
        for (int c = 1; c <= maxCol; c++) [line addObject:cells[@(r * 1000 + c)] ?: [NSNull null]];
        [rows addObject:line];
    }
    return rows;
}

static NSArray *readXlsx(NSData *data) {
    NSDictionary *files = Unzip(data, ^BOOL(NSString *n) {
        return [n isEqual:@"xl/workbook.xml"] || [n isEqual:@"xl/_rels/workbook.xml.rels"] || [n isEqual:@"xl/sharedStrings.xml"] || ([n hasPrefix:@"xl/"] && [n has:@"sheet"] && [n hasSuffix:@".xml"]);
    });
    NSMutableArray *sheets = [NSMutableArray new], *shared = [NSMutableArray new], *out = [NSMutableArray new];
    NSMutableDictionary *targets = [NSMutableDictionary new];
    void (^none)(NSString *, NSMutableString *) = ^(NSString *n, NSMutableString *t) {};
    NSData *book = files[@"xl/workbook.xml"], *rels = files[@"xl/_rels/workbook.xml.rels"], *strings = files[@"xl/sharedStrings.xml"];
    BOOL ok = book && rels && WalkXml(book, ^(NSString *name, NSDictionary *a, NSMutableString *t) {
        // r:id 带命名空间，sheetId 不带
        NSString *key = [name isEqual:@"sheet"] ? First(a, ^BOOL(NSString *k) { return [k hasSuffix:@":id"]; }) : nil;
        if (key) [sheets addObject:@[a[@"name"] ?: @"", a[key]]];
    }, none) && WalkXml(rels, ^(NSString *name, NSDictionary *a, NSMutableString *t) {
        if ([name isEqual:@"Relationship"]) targets[a[@"Id"] ?: @""] = a[@"Target"] ?: @"";
    }, none);
    if (ok && strings) {
        // 拼接富文本，跳过注音
        NSMutableString *item = [NSMutableString new];
        __block BOOL phonetic = NO;
        ok = WalkXml(strings, ^(NSString *name, NSDictionary *a, NSMutableString *text) {
            if ([name isEqual:@"si"]) [item setString:@""];
            else if ([name isEqual:@"rPh"]) phonetic = YES;
            else if ([name isEqual:@"t"]) [text setString:@""];
        }, ^(NSString *name, NSMutableString *text) {
            if ([name isEqual:@"si"]) [shared addObject:[item copy]];
            else if ([name isEqual:@"rPh"]) phonetic = NO;
            else if ([name isEqual:@"t"] && !phonetic) [item appendString:text];
        });
    }
    for (NSArray *s in sheets) {
        NSString *target = targets[s[1]];
        NSData *xml = !target ? nil : files[[target hasPrefix:@"/"] ? [target substringFromIndex:1] : [@"xl/" stringByAppendingString:target]];
        if (!ok || !xml) continue;
        NSArray *rows = readSheet(xml, shared);
        if (!rows) { ok = NO; break; }
        [out addObject:Obj(@"name", s[0], @"rows", rows, nil)];
    }
    if (!ok) Fail(@"无法读取这个表格。请确认它是 .xlsx 文件；旧版 .xls 请先用 Excel 或 WPS 另存为 .xlsx");
    return out;
}

static NSString *show(id c) { return [c isKindOfClass:[NSString class]] ? c : [c isKindOfClass:[NSNumber class]] ? JsonString(c) : @""; }
static NSString *sheetText(NSDictionary *s) {
    NSArray *lines = Each(s[@"rows"], ^id(NSArray *r) {
        NSArray *cells = Each(r, ^id(id c) { return show(c).length ? show(c) : nil; });
        return cells.count ? Join(cells, @" ") : nil;
    });
    return F(@"# %@\n%@", s[@"name"], Join(lines, @"\n"));
}

static id at(NSArray *row, NSInteger i) { return row && i >= 0 && i < (NSInteger)row.count ? row[i] : [NSNull null]; }
static NSString *word(id c) { return [c isKindOfClass:[NSString class]] ? CleanLabel(c) : @""; }
static NSNumber *number(id c) { return [c isKindOfClass:[NSNumber class]] ? c : nil; }
static int rounded(double v) { return (int)floor(v + 0.5); }

/// 右侧第一个有内容的格子，跳过空白和合并格
static id toRight(NSArray *row, NSInteger c, int reach, NSInteger *col) {
    int blanks = 0;
    for (NSInteger i = c + 1; i < (NSInteger)row.count && blanks < reach; i++) {
        id v = row[i];
        if (v == [NSNull null]) blanks++;
        else if (v != MergedCell()) { if (col) *col = i; return v; }
    }
    return nil;
}

static NSNumber *numberNear(NSArray *rows, NSInteger r, NSInteger c, NSString *key) {
    BOOL (^same)(id) = ^BOOL(id v) { return [slotOf(v)[@"key"] isEqual:key]; };
    // 右侧：允许先经过同一属性的另一种写法（力量 | STR | 50）
    NSInteger col = c;
    id v = toRight(rows[r], c, 4, &col);
    if ([v isKindOfClass:[NSString class]] && same(v)) v = toRight(rows[r], col, 4, NULL);
    if (number(v)) return v;
    for (NSInteger i = r + 1; i < MIN((NSInteger)rows.count, r + 4); i++) {
        v = at(rows[i], c);
        if (number(v)) return v;
        if ([v isKindOfClass:[NSString class]]) {
            if (!same(v)) return nil;
            NSNumber *n = number(toRight(rows[i], c, 4, NULL));
            if (n) return n;
        }
    }
    return nil;
}

#define NAME_HEAD @"技能|技能名|技能名称|名称"

static NSString *groupOf(NSString *s) {
    NSString *g = SkillGroup(SkillNormalize([[s replace:@"[①-⑳0-9:]+\\z" with:@""] stringByAppendingString:@":x"]));
    return RuleTables()[@"skillGroups"][g] ? g : nil;
}

static BOOL readSkillTables(NSArray *rows, OD *d) {
    BOOL found = NO;
    for (NSUInteger r = 0; r < rows.count; r++) {
        NSArray *row = rows[r];
        NSMutableArray *starts = [NSMutableArray new];
        for (NSUInteger i = 0; i < row.count; i++) if ([word(row[i]) matches:NAME_HEAD]) [starts addObject:Int(i)];
        for (NSUInteger k = 0; k < starts.count; k++) {
            NSInteger start = [starts[k] integerValue], end = k + 1 < starts.count ? [starts[k + 1] integerValue] : row.count, total = -1, firstNumber = NSIntegerMax;
            NSMutableArray *parts = [NSMutableArray new];
            for (NSInteger c = start + 1; c < end; c++) {
                // 表头常占两行
                NSString *a = word(row[c]), *b = word(r + 1 < rows.count ? at(rows[r + 1], c) : nil);
                NSString *const totalHead = @"成功率|总值|总计|合计|成功|普通|技能值|数值|常规", *const partHead = @"初始|初始值|基础|基础值|成长|职业|职业点|职业点数|兴趣|兴趣点|兴趣点数";
                if (total < 0 && ([a matches:totalHead] || [b matches:totalHead])) { total = c; firstNumber = MIN(firstNumber, c); }
                if ([a matches:partHead] || [b matches:partHead]) { [parts addObject:Int(c)]; firstNumber = MIN(firstNumber, c); }
            }
            if (total < 0 && !parts.count) continue;
            int blank = 0;
            for (NSUInteger i = r + 1; i < rows.count && blank < 6; i++) {
                NSArray *line = rows[i];
                NSMutableArray *texts = [NSMutableArray new];
                for (NSInteger c = start; c < MIN(firstNumber, (NSInteger)line.count); c++) if ([line[c] isKindOfClass:[NSString class]]) [texts addObject:line[c]];
                if (!texts.count) { blank++; continue; }
                NSString *raw = CleanLabel(texts[0]);
                if ([raw matches:NAME_HEAD]) break;
                blank = 0;
                NSNumber *n = number(at(line, total));
                if (!n) for (NSNumber *c in parts) {
                    NSNumber *p = number(at(line, c.integerValue));
                    if (p) n = @(n.doubleValue + p.doubleValue);
                }
                double value = n.doubleValue;
                if (!n || value < 0 || value > 200) continue;
                if (value > 0 && value < 1) value *= 100;
                NSString *spec = texts.count > 1 && ![texts[1] matches:@"[☆★○●√✓]"] ? CleanLabel(texts[1]) : @"", *group = groupOf(raw);
                NSString *name = SkillNormalize(!group || [raw has:@"("] ? raw : spec.length ? F(@"%@:%@", group, spec) : [group isEqual:@"格斗"] ? BRAWL : @"");
                if (!name.length || (!SkillKnown(name) && total < 0)) continue;
                d[@"skills"][name] = @(rounded(value));
                found = YES;
            }
        }
    }
    return found;
}

/// 没有标准表头时的退路：已知技能名右侧连续数字取最大（总值总是最大）
static void guessSkills(NSArray *rows, OD *d) {
    for (NSArray *row in rows) for (NSUInteger i = 0; i < row.count; i++) {
        NSString *label = word(row[i]), *name = SkillNormalize(label);
        if (!name.length || !SkillKnown(name) || slotOf(label)) continue;
        NSInteger col = i;
        double max = -1;
        for (NSNumber *n = number(toRight(row, col, 3, &col)); n; n = number(toRight(row, col, 1, &col))) max = MAX(max, n.doubleValue);
        if (max >= 0 && max <= 200) d[@"skills"][name] = @(rounded(max));
    }
}

static void readWeapons(NSArray *rows, OD *d) {
    for (NSUInteger r = 0; r < rows.count; r++) {
        NSArray *row = rows[r];
        NSInteger (^col)(NSString *, NSInteger) = ^NSInteger(NSString *rx, NSInteger but) {
            for (NSUInteger i = 0; i < row.count; i++) if ((NSInteger)i != but && [word(row[i]) matches:rx]) return i;
            return -1;
        };
        NSInteger nameCol = col(@"武器|武器名|武器名称", -1);
        if (nameCol < 0) continue;
        NSInteger dmg = col(@"伤害|武器伤害", nameCol);
        if (dmg < 0) continue;
        NSInteger c0 = col(@"技能|使用技能|类型|武器类型", nameCol), c1 = col(@"射程|基础射程", nameCol), c2 = col(@"次数|每轮|攻击次数|每回合", nameCol), c3 = col(@"装弹量|弹药|装弹", nameCol), c4 = col(@"故障|故障值", nameCol);
        for (NSUInteger i = r + 1; i < MIN(rows.count, r + 12); i++) {
            NSString *(^text)(NSInteger, int) = ^NSString *(NSInteger c, int max) { return Cut(show(at(rows[i], c)), max); };
            NSString *name = text(nameCol, 60), *damage = text(dmg, 60), *skill = SkillNormalize(text(c0, 40)), *times = text(c2, 20);
            if (!name.length || !damage.length || [name matches:@"[0-9]+"]) continue;
            [d[@"weapons"] addObject:WeaponFrom(Obj(@"name", name, @"skill", skill.length ? skill : BRAWL, @"damage", damage, @"range", text(c1, 30), @"attacks", times.length ? times : @"1",
                @"ammo", text(c3, 20), @"malfunction", text(c4, 10), nil))];
        }
    }
}

static OD *parseSheet(NSArray *rows) {
    OD *d = NewDraft(@"xlsx");
    NSMutableSet *seen = [NSMutableSet new];
    NSMutableArray *story = [NSMutableArray new];
    NSArray *titles = RuleTables()[@"storyFields"];
    for (NSUInteger r = 0; r < rows.count; r++) {
        NSArray *row = rows[r];
        for (NSUInteger c = 0; c < row.count; c++) {
            NSString *s = word(row[c]);
            if (!s.length) continue;
            OD *slot = slotOf(s);
            if (slot) {
                if ([seen containsObject:slot]) continue;
                NSNumber *n = numberNear(rows, r, c, slot[@"key"]);
                if (n && n.doubleValue > 0 && n.doubleValue < 1000) {
                    [seen addObject:slot];
                    putValue(d, s, rounded(n.doubleValue), NO);
                }
                continue;
            }
            NSString *field = textField(s);
            id v = toRight(row, c, 3, NULL);
            if (field) {
                if ([v isKindOfClass:[NSString class]] && !slotOf(v) && !RuleTables()[@"textFields"][CleanLabel(v)]) setText(d, field, v);
                continue;
            }
            if (![titles containsObject:s]) continue;
            if (!v && r + 1 < rows.count) v = at(rows[r + 1], c);
            if ([v isKindOfClass:[NSString class]] && ![titles containsObject:CleanLabel(v)]) [story addObject:F(@"【%@】%@", s, v)];
        }
    }
    d[@"backstory"] = Join(story, @"\n");
    if (!readSkillTables(rows, d)) {
        guessSkills(rows, d);
        if ([d[@"skills"] count]) [d[@"warnings"] addObject:@"没有找到标准的技能表头，技能值是按位置推测的，请逐项核对"];
    }
    readWeapons(rows, d);
    return d;
}

OD *ParseSheets(NSArray *sheets) {
    // 半自动卡常带说明页和职业表，只用识别到最多属性的那一页取主数据
    NSArray *drafts = Sorted(Each(sheets, ^id(OD *s) { return parseSheet(s[@"rows"]); }), ^NSComparisonResult(id a, id b) { return [Int(MissingAttrs(a).count) compare:Int(MissingAttrs(b).count)]; });
    OD *best = drafts.count ? drafts[0] : NewDraft(@"xlsx");
    NSUInteger missing = MissingAttrs(best).count;
    if (missing > 4) {
        OD *d = missing == 8 ? NewDraft(@"xlsx") : best;
        [d[@"warnings"] addObject:@"表格里没有找到 COC 角色卡的属性栏，请确认文件是否正确，或改用 AI 整理"];
        return d;
    }
    for (NSUInteger i = 1; i < drafts.count; i++) {
        OD *x = drafts[i];
        if (MissingAttrs(x).count <= 4) continue;
        if (![best[@"backstory"] length]) best[@"backstory"] = x[@"backstory"];
        if (![best[@"weapons"] count]) best[@"weapons"] = x[@"weapons"];
    }
    return best;
}

// ---------- 世界书 ----------
// 宽松读取外来 JSON，规则与 JavaScript 的 ?? 和真值判断一致。

static id either(id d, NSString *a, NSString *b) { return jget(d, a) ?: jget(d, b); }
static BOOL truthy(id v) {
    if (!v || v == [NSNull null]) return NO;
    if ([v isKindOfClass:[NSString class]]) return [v length] > 0;
    return ![v isKindOfClass:[NSNumber class]] || [v doubleValue] != 0;
}
static NSString *str(id v) { return !v || v == [NSNull null] ? @"" : [v isKindOfClass:[NSString class]] ? v : JsonString(v); }
static NSNumber *num(id v) { return !v ? nil : [v isKindOfClass:[NSNumber class]] && !IsBool(v) ? v : [v isKindOfClass:[NSString class]] ? @([v doubleValue]) : @0; }

static NSArray *loreEntries(id v) {
    id e = jget(v, @"entries");
    if ([e isKindOfClass:[NSArray class]]) return e;
    if (![e isKindOfClass:[NSDictionary class]]) return @[];
    // 数字键按数值排序，与 JavaScript 的对象遍历顺序相同
    long long (^order)(NSString *) = ^long long(NSString *k) { return [k matches:@"[0-9]{1,10}"] ? k.longLongValue : LLONG_MAX; };
    NSArray *keys = Sorted([e allKeys], ^NSComparisonResult(id a, id b) { long long x = order(a), y = order(b); return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame; });
    return Each(keys, ^id(id k) { return e[k]; });
}
BOOL IsLorebook(id v) {
    NSArray *all = loreEntries(v);
    return all.count && !First(all, ^BOOL(id e) { return ![e isKindOfClass:[NSDictionary class]] || !e[@"content"]; });
}
static NSArray *words(id e) {
    NSArray *a = [e isKindOfClass:[NSArray class]] ? Each(e, ^id(id x) { return str(x); }) : [e isKindOfClass:[NSString class]] ? [[e swap:@"，" to:@","] split:@","] : @[];
    return Each(a, ^id(NSString *s) { return s.trimmed.length ? s.trimmed : nil; });
}
NSArray *ParseLorebook(id v) {
    if (!IsLorebook(v)) Fail(@"JSON 不是可识别的世界书");
    NSMutableArray *out = [NSMutableArray new];
    int i = 0;
    for (OD *e in loreEntries(v)) {
        i++;
        NSArray *keys = words(either(e, @"key", @"keys"));
        double logic = num(jget(e, @"selectiveLogic") ?: jget(jget(e, @"extensions"), @"selectiveLogic")).doubleValue;
        // 与 SillyTavern 的 selectiveLogic 编号一致
        NSArray *codes = @[@"any", @"notAll", @"notAny", @"all"];
        id selective = jget(e, @"selective"), title = truthy(jget(e, @"comment")) ? e[@"comment"] : truthy(jget(e, @"name")) ? e[@"name"] : keys.count ? keys[0] : F(@"词条 %d", i);
        [out addObject:Obj(@"id", NewId(), @"title", Cut(str(title), 100), @"keys", keys, @"secondary", IsBool(selective) && ![selective boolValue] ? @[] : words(either(e, @"keysecondary", @"secondary_keys")),
            @"logic", logic >= 0 && logic < 4 && logic == floor(logic) ? codes[(int)logic] : @"any", @"content", str(jget(e, @"content")), @"constant", Bool(truthy(jget(e, @"constant"))),
            @"enabled", Bool(e[@"enabled"] ? truthy(e[@"enabled"]) : !truthy(jget(e, @"disable"))), @"order", num(either(e, @"order", @"insertion_order")) ?: @100,
            @"caseSensitive", Bool(truthy(either(e, @"caseSensitive", @"case_sensitive"))), nil)];
    }
    return out;
}

static BOOL loreHit(NSString *key, NSString *text, BOOL caseSensitive) {
    NSArray *m = [key fullGroups:@"(?s)/(.{1,200})/([a-z]*)"];
    if (!m) return !key.length || [text rangeOfString:key options:caseSensitive ? NSLiteralSearch : NSCaseInsensitiveSearch].location != NSNotFound;
    // 外来的正则可能写得很慢，限时执行，太慢的只试一次
    static NSMutableSet *slow;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ slow = [NSMutableSet new]; });
    @synchronized (slow) { if ([slow containsObject:key]) return NO; }
    NSRegularExpressionOptions o = 0;
    if ([m[2] has:@"i"]) o |= NSRegularExpressionCaseInsensitive;
    if ([m[2] has:@"m"]) o |= NSRegularExpressionAnchorsMatchLines;
    if ([m[2] has:@"s"]) o |= NSRegularExpressionDotMatchesLineSeparators;
    NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:m[1] options:o error:NULL];
    __block BOOL hit = NO, late = !r;
    CFAbsoluteTime limit = CFAbsoluteTimeGetCurrent() + 0.3;
    [r enumerateMatchesInString:text options:NSMatchingReportProgress range:NSMakeRange(0, text.length) usingBlock:^(NSTextCheckingResult *x, NSMatchingFlags f, BOOL *stop) {
        if (x) hit = YES; else if (CFAbsoluteTimeGetCurrent() > limit) late = YES;
        *stop = hit || late;
    }];
    if (late) @synchronized (slow) { [slow addObject:key]; }
    return hit;
}

NSArray *TriggerLore(NSArray *entries, NSString *text) {
    NSArray *hits = Where(entries, ^BOOL(OD *e) {
        if (!jbool(e, @"enabled") || jstr(e, @"content").blank) return NO;
        if (jbool(e, @"constant")) return YES;
        BOOL cs = jbool(e, @"caseSensitive");
        if (!First(jstrs(e, @"keys"), ^BOOL(NSString *k) { return loreHit(k, text, cs); })) return NO;
        NSArray *more = jstrs(e, @"secondary");
        if (!more.count) return YES;
        NSUInteger n = Where(more, ^BOOL(NSString *k) { return loreHit(k, text, cs); }).count;
        NSString *logic = jstr(e, @"logic");
        return [logic isEqual:@"all"] ? n == more.count : [logic isEqual:@"notAny"] ? n == 0 : [logic isEqual:@"notAll"] ? n < more.count : n > 0;
    });
    return Sorted(hits, ^NSComparisonResult(id a, id b) { double x = jdbl(a, @"order"), y = jdbl(b, @"order"); return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame; });
}

// ---------- 酒馆角色卡 ----------

BOOL IsPng(NSData *d) { return d.length > 8 && !memcmp(d.bytes, "\x89PNG", 4); }

/// 读出 PNG 里的 chara / ccv3 文本块，优先较新的 ccv3
static id readPng(NSData *data) {
    const unsigned char *b = data.bytes;
    NSMutableDictionary *found = [NSMutableDictionary new];
    unsigned long long p = 8, n = data.length;
    while (p + 12 <= n) {
        const unsigned char *c = b + p;
        unsigned long long len = (unsigned)c[0] << 24 | c[1] << 16 | c[2] << 8 | c[3];
        if (p + 12 + len > n) break;
        BOOL plainText = !memcmp(c + 4, "tEXt", 4), wide = !memcmp(c + 4, "iTXt", 4);
        const char *body = (const char *)c + 8, *end = body + len, *zero = memchr(body, 0, (size_t)len);
        if ((plainText || wide) && zero) {
            NSString *key = [[[NSString alloc] initWithBytes:body length:zero - body encoding:NSISOLatin1StringEncoding] lowercaseString];
            if ([key isEqual:@"chara"] || [key isEqual:@"ccv3"]) {
                const char *from = zero + 1;
                // iTXt：压缩标志、压缩方式、语言\0、译名\0
                if (wide && end - from > 2) {
                    if (*from == 1) Fail(@"这张角色卡使用了压缩数据，暂不支持；请在酒馆里导出为 JSON");
                    from += 2;
                    for (int i = 0; i < 2; i++) {
                        const char *z = memchr(from, 0, end - from);
                        if (z) from = z + 1;
                    }
                }
                found[key] = [[NSString alloc] initWithBytes:from length:end - from encoding:NSISOLatin1StringEncoding];
            }
        }
        if (!memcmp(c + 4, "IEND", 4)) break;
        p += 12 + len;
    }
    NSString *raw = found[@"ccv3"] ?: found[@"chara"];
    if (!raw) Fail(@"这张图片里没有角色卡数据");
    id v = JsonParseKeepingNull(Base64Decode(raw.trimmed));
    if (!v) Fail(@"图片里的角色卡数据已损坏");
    return v;
}

static id cardBody(id v) { return jget(v, @"data") ?: v; }
BOOL IsTavern(id v) {
    id c = cardBody(v);
    return [c isKindOfClass:[NSDictionary class]] && [jget(c, @"name") isKindOfClass:[NSString class]] && (c[@"description"] || c[@"personality"] || c[@"first_mes"]);
}
OD *ParseTavern(id v) {
    if (!IsTavern(v)) Fail(@"JSON 不是可识别的酒馆角色卡");
    id c = cardBody(v), book = jget(c, @"character_book");
    NSString *name = jstr(c, @"name").trimmed;
    NSArray *parts = Each(@[@[@"", @"description"], @[@"【性格】", @"personality"], @[@"【处境】", @"scenario"]], ^id(NSArray *p) {
        NSString *s = [[jstr(c, p[1]).trimmed replace:@"(?i)\\{\\{char\\}\\}|<BOT>" with:name] replace:@"(?i)\\{\\{user\\}\\}|<USER>" with:@"调查员"];
        return s.length ? [p[0] stringByAppendingString:s] : nil;
    });
    OD *d = NewDraft(@"tavern");
    d[@"name"] = name;
    d[@"backstory"] = Join(parts, @"\n\n");
    [d[@"warnings"] addObject:@"酒馆卡只有人设，没有 COC 数值；可以用“AI 补全数值”或手动填写"];
    // 内嵌世界书为空或格式不对时，不影响导入人设
    return Obj(@"draft", d, @"lore", IsLorebook(book) ? ParseLorebook(book) : @[], nil);
}

// ---------- 按文件类型导入 ----------

static NSString *extOf(NSString *name) { return name.pathExtension.lowercaseString; }
static void guard(NSString *name, NSData *data) {
    NSString *to = @{ @"xls": @".xlsx", @"et": @".xlsx", @"doc": @".docx", @"wps": @".docx" }[extOf(name)];
    if (to) Fail(@"不支持旧格式 .%@，请先用 Office 或 WPS 另存为 %@", extOf(name), to);
    // iPhone 4 只有 512 MB 内存，上限低于另外两端
    if (data.length > 20 * 1024 * 1024) Fail(@"文件超过 20 MB，请先拆分");
    if (!data.length) Fail(@"文件是空的");
}
static NSString *documentText(NSString *name, NSData *data) {
    NSString *text;
    if ([extOf(name) isEqual:@"pdf"]) {
        NSArray *pages = ReadPdf(data);
        text = JoinPdfLines(Join(pages, @"\n\n"));
        if ([text replace:SP @"+" with:@""].length < pages.count * 15) Fail(@"这个 PDF 几乎没有可提取的文字，可能是扫描图片。目前不支持图片识字，请先用其他工具转成文字版");
    } else text = [extOf(name) isEqual:@"docx"] ? ReadDocx(data) : Tidy(DecodeText(data));
    if (!text.length) Fail(@"文件里没有可用的文字");
    return text;
}
static id readJson(NSData *data) {
    id v = JsonParseKeepingNull([DecodeText(data) dataUsingEncoding:NSUTF8StringEncoding]);
    if (!v) Fail(@"JSON 文件格式不正确");
    return v;
}

OD *ImportCard(NSString *name, NSData *data) {
    guard(name, data);
    NSString *ext = extOf(name);
    if ([ext isEqual:@"xlsx"] || [ext isEqual:@"xlsm"]) {
        NSArray *sheets = readXlsx(data);
        OD *d = ParseSheets(sheets);
        return Obj(@"draft", d, @"text", Join(Each(sheets, ^id(OD *s) { return sheetText(s); }), @"\n\n"), @"lore", @[], @"needsAi", Bool(MissingAttrs(d).count > 0), nil);
    }
    if (IsPng(data) || [ext isEqual:@"json"]) {
        OD *t = ParseTavern(IsPng(data) ? readPng(data) : readJson(data)), *d = t[@"draft"];
        return Obj(@"draft", d, @"text", F(@"姓名：%@\n%@", d[@"name"], d[@"backstory"]), @"lore", t[@"lore"], @"needsAi", @YES, nil);
    }
    NSString *text = documentText(name, data);
    OD *d = ParseTextCard(text);
    if ([ext isEqual:@"pdf"] || [ext isEqual:@"docx"]) d[@"source"] = @"document";
    return Obj(@"draft", d, @"text", text, @"lore", @[], @"needsAi", Bool(MissingAttrs(d).count > 0), nil);
}

OD *ImportBook(NSString *name, NSData *data, NSString *role) {
    guard(name, data);
    OD *book = BookFrom(Obj(@"id", NewId(), @"role", role, @"title", Cut(name.stringByDeletingPathExtension, 100), @"createdAt", @(NowMs()), nil));
    BOOL png = IsPng(data);
    if (!png && ![extOf(name) isEqual:@"json"]) return With(book, @"text", documentText(name, data), nil);
    id v = png ? readPng(data) : readJson(data);
    // 规则包自带用途标记，从哪个入口导入都算规则书
    if (RulePackMatches(v)) return RulePackRead(v, book[@"title"]);
    if (IsLorebook(v)) {
        NSString *title = Cut(str(jget(v, @"name")), 100);
        return With(book, @"kind", @"lorebook", @"entries", ParseLorebook(v), @"title", title.length ? title : book[@"title"], nil);
    }
    if (!IsTavern(v)) return With(book, @"text", JsonPretty(v), nil);
    NSArray *lore = ParseTavern(v)[@"lore"];
    if (!lore.count) Fail(@"这是酒馆角色卡，且没有内嵌世界书；请到角色卡页面导入");
    return With(book, @"kind", @"lorebook", @"entries", lore, nil);
}
