import Foundation
import XCTest
@testable import D101Core

/// 逐条运行 shared/spec 里的全部标准用例，确保 Swift 实现与 Windows/Android 完全一致。
final class SpecTests: XCTestCase {
    private static let uuidRx = Rx.make("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", options: [.caseInsensitive])

    private var specDir: URL {
        if let root = ProcessInfo.processInfo.environment["AICOC_REPO_ROOT"] {
            return URL(fileURLWithPath: root).appendingPathComponent("shared/spec")
        }
        // 根据测试文件相对路径向上查找仓库根 shared/spec
        let here = URL(fileURLWithPath: #filePath)
        return here
            .deletingLastPathComponent() // D101CoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // D101Core
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("shared/spec")
    }

    private func enc<T: Encodable>(_ v: T) throws -> JsonValue { try JsonValue.from(v) }
    private func dec<T: Decodable>(_ v: JsonValue, as type: T.Type = T.self) throws -> T { try v.decode(type) }
    private func at<T: Decodable>(_ x: JsonValue, _ key: String, as type: T.Type = T.self) throws -> T {
        guard let v = x[key] else { throw CocError("缺少字段 \(key)") }
        return try v.decode(type)
    }
    private func opt<T: Decodable>(_ x: JsonValue, _ key: String, as type: T.Type = T.self) throws -> T? {
        guard let v = x[key], !v.isNull else { return nil }
        return try v.decode(type)
    }
    private func intVal(_ x: JsonValue, _ key: String, fallback: Int = 0) -> Int {
        x[key]?.intValue ?? fallback
    }
    private func occ(_ x: JsonValue) throws -> Occupation {
        let name = try at(x, "occupation", as: String.self)
        guard let o = Chargen.find(name) else { throw CocError("未知职业 \(name)") }
        return o
    }
    private func shown(_ t: TestResult) throws -> JsonValue {
        .object(["result": try enc(t), "text": .string(RpgRules.describe(t))])
    }

    private func grid(_ x: JsonValue) throws -> MapGrid { MapGrid(try at(x, "map", as: BattleMap.self)) }
    private func spot(_ x: JsonValue, _ key: String) throws -> Cell { try Cell.parse(try at(x, key, as: String.self)) }
    private func spots(_ x: JsonValue, _ key: String) throws -> Set<Cell> {
        let list: [String] = try opt(x, key) ?? []
        return Set(try list.map { try Cell.parse($0) })
    }
    private func named(_ cells: [Cell]) -> JsonValue { .array(cells.map { .string($0.description) }) }

    private func cell(_ e: JsonValue) -> SheetCell {
        switch e {
        case .object: return .merged
        case .null: return .empty
        case .string(let s): return .text(s)
        case .number(let n): return .number(n)
        default: return .empty
        }
    }

    private func replayed(_ x: JsonValue) throws -> GameState { GameLog.replay(base: try at(x, "seats"), log: try at(x, "log")) }
    private func campaign(_ x: JsonValue) throws -> Campaign { Campaign(id: "c", memories: try opt(x, "campaign", as: [Memory].self)) }

    private func ledgerState(_ x: JsonValue) throws -> JsonValue {
        var s = try replayed(x)
        if let story = try opt(x, "story", as: String.self) { s.story = story }
        var camp = try campaign(x)
        camp.consequences = try opt(x, "consequences", as: [Consequence].self)
        camp.standings = try opt(x, "standings", as: [Standing].self)
        let saved = Ledger.save(camp, s)
        let state = s
        let due: [String] = state.consequences.map(\.value).filter { Ledger.due(state, $0) }.map(\.id)
        let attitudes: [String] = state.standings.map { Ledger.line($0.value) }
        let results: [String] = state.consequences.map { Ledger.line($0.value) }
        let recalled: [JsonValue] = try Ledger.recall(state, camp).map { e -> JsonValue in
            return .object(["id": Ledger.idOf(e).map { JsonValue.string($0) } ?? .null, "vis": try enc(e.vis)])
        }
        let keptConsequences: [String] = (saved.consequences ?? []).map { c -> String in c.done ? "\(c.id) done" : c.id }
        let keptStandings: [String] = (saved.standings ?? []).map { c -> String in "\(c.id) \(c.level)" }
        return .object([
            "due": try enc(due), "lines": try enc(attitudes + results), "recall": .array(recalled),
            "saved": try enc(keptConsequences + keptStandings),
        ])
    }

    private func journeyState(_ x: JsonValue) throws -> JsonValue {
        let s = try replayed(x)
        let camp: Campaign = try at(x, "campaign")
        let saved = Ledger.save(camp, s)
        let projects: [String] = s.projects.map { p -> String in "\(p.name) \(p.done)/\(p.need)" }
        let free: [Int] = s.investigators.map { Journey.freeDays(s, $0.id) }
        let keptPlaces: [String] = (saved.places ?? []).map(\.id)
        let keptProjects: [String] = (saved.projects ?? []).map { p -> String in "\(p.id) \(p.done)" }
        let time: JsonValue = try saved.time.map { try enc($0) } ?? .null
        return .object([
            "hours": .number(Double(s.hours)), "here": s.hereId.map { JsonValue.string($0) } ?? .null,
            "places": try enc(s.places.map(\.value.name)), "projects": try enc(projects), "free": try enc(free),
            "recall": try enc(Ledger.recall(s, camp)), "time": time, "saved": try enc(keptPlaces + keptProjects),
        ])
    }

    private func runFn(_ fn: String, _ x: JsonValue, _ ox: OrderedJsonValue, _ rng: @escaping Rng) throws -> JsonValue {
        switch fn {
        case "thinkingPlan": return try enc(Thinking.plan(dec(x, as: LlmProfile.self)))
        case "newer": return .bool(Updater.newer(try at(x, "a"), try at(x, "b")))
        case "parseIdeas": return try enc(Prompts.parseIdeas(x.stringValue ?? ""))
        case "releaseNotes": return .string(Updater.plainNotes(x.stringValue ?? ""))
        case "parseRelease":
            let rawText = try JsonCodec.encodeString(x)
            return try enc(Updater.parse(rawText))
        case "rollDice": return try enc(Dice.roll(x.stringValue ?? "", rng: rng))
        case "diceRange": return try enc(Dice.range(x.stringValue ?? ""))
        case "rollPercentile": return try enc(Dice.percentile(bonus: x.intValue ?? 0, rng: rng))
        case "judge":
            let skill = intVal(x, "skill")
            let diff: Difficulty = try at(x, "difficulty")
            let all = (1...100).map { Rules.judge($0, skill: skill, difficulty: diff) }
            return .object([
                "levels": .string(all.map { "\($0.level.ordinal)" }.joined()),
                "success": .string(all.map { $0.success ? "1" : "0" }.joined()),
            ])
        case "check":
            let c = Rules.check(skill: intVal(x, "skill"), difficulty: try at(x, "difficulty"), bonus: intVal(x, "bonus"), rng: rng)
            var obj = try enc(c).objectValue ?? [:]
            obj["luckCost"] = Rules.luckCost(c).map { .number(Double($0)) } ?? .null
            return .object(obj)
        case "opposed":
            let a = x["a"]!, b = x["b"]!
            return .string(Rules.opposed(skillA: intVal(a, "skill"), a: try at(a, "level"), skillB: intVal(b, "skill"), b: try at(b, "level")))
        case "resolveMelee":
            let mode: String = try at(x, "mode")
            return .string(Rules.resolveMelee(attack: try at(x, "attack"), defend: try at(x, "defend"), dodge: mode == "dodge"))
        case "damageBonus":
            let (db, build) = Rules.damageBonus(str: intVal(x, "str"), siz: intVal(x, "siz"))
            return .object(["db": .string(db), "build": .number(Double(build))])
        case "derive": return try enc(Rules.derive(try at(x, "attrs"), age: intVal(x, "age")))
        case "ageRule": return try enc(Rules.ageRule(x.intValue ?? 0))
        case "applyAge":
            let rawSplit: [String: Int] = try at(x, "split")
            var split: [Attr: Int] = [:]
            for (k, v) in rawSplit { if let a = Attr(rawValue: k) { split[a] = v } }
            return try enc(Rules.applyAge(try at(x, "attrs"), age: intVal(x, "age"), split: split, rng: rng))
        case "parseSanLoss": return try enc(Rules.parseSanLoss(x.stringValue ?? ""))
        case "sanCheck":
            return try enc(Rules.sanCheck(
                san: intVal(x, "san"), dayStartSan: intVal(x, "dayStartSan"), lostToday: intVal(x, "lostToday"),
                loss: try at(x, "loss"), bonus: intVal(x, "bonus"), rng: rng
            ))
        case "applyDamage":
            return try enc(Rules.applyDamage(
                hp: intVal(x, "hp"), hpMax: intVal(x, "hpMax"),
                majorWound: try at(x, "majorWound"), damage: intVal(x, "damage"), armor: intVal(x, "armor")
            ))
        case "improveSkill": return try enc(Rules.improveSkill(x.intValue ?? 0, rng: rng))
        case "enemyInjury": return .string(Rules.enemyInjury(hp: intVal(x, "hp"), hpMax: intVal(x, "hpMax")))
        case "cocDamage":
            return try enc(Rules.cocDamage(
                try at(x, "expr"), db: try at(x, "db"), extreme: try at(x, "extreme"), impale: try at(x, "impale"), rng: rng
            ))
        case "cocFirearm":
            return try enc(Rules.cocFirearm(
                skill: intVal(x, "skill"), difficulty: try at(x, "difficulty"), bonus: intVal(x, "bonus"),
                malfunction: intVal(x, "malfunction"), mode: try at(x, "mode"), shots: intVal(x, "shots"), rng: rng
            ))
        case "rollMadness": return try enc(Rules.rollMadness(rng: rng))
        case "tickConditions":
            return try enc(Rules.tickConditions(try at(x, "conditions"), rounds: try opt(x, "rounds")))

        case "normalizeSkill":
            let name = Skills.normalize(x.stringValue ?? "")
            let a = Attrs(STR: 50, CON: 60, SIZ: 65, DEX: 55, APP: 45, INT: 70, POW: 60, EDU: 70)
            return .object([
                "name": .string(name),
                "known": .bool(Skills.isKnown(name)),
                "base": .number(Double(Skills.base(name, attrs: a))),
            ])
        case "cleanLabel": return .string(Skills.cleanLabel(x.stringValue ?? ""))

        case "derivedOf": return try enc(dec(x, as: Character.self).derived)
        case "initialStatus": return try enc(Status.initial(dec(x, as: Character.self)))
        case "resolveValue": return try enc(Sheet.resolve(try at(x, "character"), raw: try at(x, "name")))
        case "weaponDamage": return .string(Sheet.weaponDamage(try at(x, "character"), damage: try at(x, "damage")))
        case "settle":
            return try enc(Sheet.settle(
                try at(x, "character"), status: try at(x, "status"), rng: rng,
                latest: try opt(x, "latest"), game: try opt(x, "game") ?? ""
            ))
        case "settleState":
            return try enc(Sheet.settled(
                try at(x, "character"), status: try at(x, "status"),
                latest: try opt(x, "latest"), game: try opt(x, "game") ?? ""
            ))

        case "bagParse":
            let p = Backpack.parse(x.stringValue ?? "")
            return .object(["name": .string(p.name), "count": p.count.map { .number(Double($0)) } ?? .null])
        case "bagOf": return try enc(Backpack.of(try at(x, "items"), try opt(x, "bag")))
        case "bagWrite":
            let w = Backpack.write(try dec(x, as: [BagItem].self))
            return .object(["items": try enc(w.items), "bag": try w.bag.map { try enc($0) } ?? .null])
        case "bagAdd": return try enc(try Backpack.add(try at(x, "bag"), try at(x, "add")))
        case "bagRemove":
            let r = try Backpack.remove(try at(x, "bag"), try at(x, "remove"))
            return .object(["list": try enc(r.list), "removed": try enc(r.removed)])
        case "bagMove":
            let r = try Backpack.take(try at(x, "from"), id: try at(x, "id"), count: try opt(x, "count"))
            return .object(["from": try enc(r.left), "to": try enc(try Backpack.put(try at(x, "to"), r.taken))])
        case "bagStore":
            return try enc(try Backpack.store(try at(x, "system"), try at(x, "bag"), id: try at(x, "id"), box: try opt(x, "box"), count: try opt(x, "count")))
        case "bagKnown":
            guard let g = Backpack.known(try at(x, "system"), try at(x, "name")) else { return .null }
            return try enc(g)
        case "bagLoad":
            let c = try dec(x, as: Character.self)
            return try enc(Backpack.load(c, c.held))
        case "bagDescribe": return .string(Backpack.describe(try dec(x, as: [BagItem].self)))
        case "bagMerge": return try enc(Backpack.merge(try at(x, "latest"), before: try at(x, "before"), now: try at(x, "now")))
        case "bagPatch":
            let set: StatusPatch = try at(x, "set")
            return try enc(set.applyTo(try at(x, "status")))

        case "rollAttrs": return try enc(Chargen.rollAttrs(rng: rng))
        case "rollLuck": return .number(Double(try Chargen.rollLuck(age: x.intValue ?? 0, rng: rng)))
        case "checkPointBuy": return try enc(Chargen.checkPointBuy(dec(x, as: Attrs.self)))
        case "autoAgeSplit":
            guard let sp = try Chargen.autoAgeSplit(try at(x, "attrs"), age: intVal(x, "age")) else { return .null }
            return try enc(sp)
        case "occupationInfo":
            let o = try occ(x)
            let a: Attrs = try at(x, "attrs")
            return .object([
                "points": .number(Double(Chargen.occupationPoints(o, attrs: a))),
                "interest": .number(Double(Chargen.interestPoints(a))),
                "text": .string(Chargen.describe(o)),
            ])
        case "checkAllocation":
            var alloc: Allocation = try at(x, "allocation")
            alloc.occupationOrder = ox["allocation"]?["occupation"]?.objectKeys ?? []
            alloc.interestOrder = ox["allocation"]?["interest"]?.objectKeys ?? []
            return try enc(Chargen.check(try at(x, "attrs"), occupation: try occ(x), allocation: alloc))
        case "fitAllocation":
            let a: Attrs = try at(x, "attrs")
            var alloc: Allocation = try at(x, "allocation")
            alloc.occupationOrder = ox["allocation"]?["occupation"]?.objectKeys ?? []
            alloc.interestOrder = ox["allocation"]?["interest"]?.objectKeys ?? []
            let f = Chargen.fit(a, occupation: try occ(x), allocation: alloc)
            var obj = try enc(f).objectValue ?? [:]
            obj["values"] = try enc(Chargen.skillValues(a, f))
            return .object(obj)
        case "unmatchedSkills":
            return try enc(Chargen.unmatchedSkills(try occ(x), try at(x, "skills")))

        case "splitChunks": return try enc(Retrieval.splitChunks(x.stringValue ?? ""))
        case "estimateTokens": return .number(Double(Retrieval.estimateTokens(x.stringValue ?? "")))
        case "tokenize": return try enc(Retrieval.tokenize(x.stringValue ?? ""))
        case "search":
            let bm = Bm25(Retrieval.splitChunks(try at(x, "text")))
            let hits = bm.search(try at(x, "query"), limit: intVal(x, "limit"))
            return .array(hits.map { .object(["id": .number(Double($0.chunk.id)), "score": .number($0.score)]) })

        case "parseTextCard":
            let d = TextCard.parse(x.stringValue ?? "")
            return .object([
                "draft": try enc(d),
                "review": try enc(Drafts.review(d)),
                "character": try enc(Drafts.toCharacter(d)),
            ])
        case "parseSheets":
            let sheets = (x.arrayValue ?? []).map { s -> SheetData in
                let name = s["name"]?.stringValue ?? ""
                let rows = (s["rows"]?.arrayValue ?? []).map { r in (r.arrayValue ?? []).map(cell) }
                return SheetData(name: name, rows: rows)
            }
            return try enc(XlsxCard.parse(sheets))
        case "parseLorebook": return try enc(try Lorebook.parse(x))
        case "triggerLore":
            let entries = try Lorebook.parse(x["book"]!)
            return try enc(Lorebook.trigger(entries, text: try at(x, "text")).map(\.content))
        case "parseTavernCard": return try enc(try Tavern.parse(x))
        case "joinPdfLines": return .string(Documents.joinPdfLines(x.stringValue ?? ""))
        case "tidy": return .string(Documents.tidy(x.stringValue ?? ""))

        case "rpgSuggest":
            return try enc(try RpgChargen.suggest(
                try at(x, "system"), job: try at(x, "class"),
                origin: x["origin"]?.stringValue ?? "", level: intVal(x, "level")
            ))
        case "rpgCheck":
            var spec = try dec(x, as: RpgSpec.self)
            spec.skillOrder = ox["skills"]?.objectKeys ?? []
            return try enc(RpgChargen.check(spec))
        case "rpgFit":
            var spec = try dec(x, as: RpgSpec.self)
            spec.skillOrder = ox["skills"]?.objectKeys ?? []
            return try enc(try RpgChargen.fit(spec))
        case "rpgBuild":
            var spec = try dec(x, as: RpgSpec.self)
            spec.skillOrder = ox["skills"]?.objectKeys ?? []
            let c = RpgChargen.build(spec)
            let weapons = try c.weapons.map { w -> JsonValue in
                .object([
                    "hit": try enc(try RpgRules.weaponHit(c, w)),
                    "damage": .string(try RpgRules.weaponDamage(c, w)),
                ])
            }
            return .object([
                "card": try enc(c),
                "summary": try enc(try RpgRules.summary(c)),
                "sheet": .string(Prompts.characterSheet(c)),
                "status": try enc(Status.initial(c)),
                "weapons": .array(weapons),
            ])
        case "rpgLevelUp":
            let (c, note) = try RpgChargen.levelUp(dec(x, as: Character.self))
            return .object([
                "hpMax": c.hpMax.map { .number(Double($0)) } ?? .null,
                "rpg": c.rpg.map { try! enc($0) } ?? .null,
                "note": .string(note),
            ])
        case "rpgPointCost":
            guard let cost = RpgChargen.pointCost(try dec(x, as: [Int].self)) else { return .null }
            return .number(Double(cost))
        case "rpgRollScores": return try enc(RpgChargen.rollScores(rng: rng))
        case "rpgCanonical": return .string(RpgRules.canonical(try at(x, "system"), try at(x, "name")))
        case "rpgResolve":
            return try enc(try RpgRules.resolve(try at(x, "character"), try at(x, "name"), status: try opt(x, "status")))
        case "rpgWeapon":
            let c: Character = try at(x, "character")
            let w: Weapon = try at(x, "weapon")
            return .object([
                "hit": try enc(try RpgRules.weaponHit(c, w)),
                "damage": .string(try RpgRules.weaponDamage(c, w)),
            ])
        case "rpgDoubleDice": return .string(RpgRules.doubleDice(x.stringValue ?? ""))
        case "rpgD20":
            return try shown(RpgRules.d20(
                modifier: intVal(x, "modifier"), parts: "加值", target: try opt(x, "target"),
                mode: intVal(x, "mode"), attack: try at(x, "attack"), rng: rng
            ))
        case "rpgD10":
            return try shown(RpgRules.d10(modifier: intVal(x, "modifier"), parts: "加值", target: try opt(x, "target"), rng: rng))
        case "rpgFree":
            return try shown(try RpgRules.free(
                dice: try at(x, "dice"), value: intVal(x, "value"), parts: "数值",
                modifier: intVal(x, "modifier"), target: try opt(x, "target"), low: try at(x, "low"), rng: rng
            ))
        case "rpgHurt":
            return try enc(try RpgRules.hurt(try at(x, "character"), try at(x, "status"), damage: intVal(x, "amount"), options: try at(x, "options")))
        case "rpgHeal":
            return try enc(try RpgRules.heal(try at(x, "character"), try at(x, "status"), amount: intVal(x, "amount")))
        case "rpgDeathSave":
            let (t, ch) = try RpgRules.deathSave(try at(x, "character"), try at(x, "status"), rng: rng)
            return .object(["result": try shown(t), "change": try enc(ch)])
        case "rpgRest":
            return try enc(try RpgRules.rest(try at(x, "character"), try at(x, "status"), kind: try at(x, "kind"), hitDice: intVal(x, "hitDice"), rng: rng))
        case "rpgInitiative":
            return try shown(try RpgRules.initiative(try at(x, "character"), status: nil, rng: rng))
        case "rpgText":
            return try enc(RpgText.parse(try at(x, "system"), try at(x, "text")))

        case "ruleSheet":
            let checked = try (try at(x, "sheet", as: RuleSheet.self)).checked()
            return .object([
                "sheet": try enc(checked),
                "text": .string(checked.toText()),
                "card": try enc(checked.newCard("新人")),
                "filled": try enc(checked.fill(try at(x, "character"))),
            ])
        case "ruleMap": return try enc(RuleSheet.parseMap(x.stringValue ?? ""))
        case "ruleResources":
            let list = RuleSheet.parseResources(x.stringValue ?? "")
            return .object(["list": try enc(list), "text": .string(RuleSheet.resourceText(list))])
        case "rulePack":
            guard RulePack.matches(x) else { throw CocError("不是规则包") }
            var b = try RulePack.read(x, fallbackTitle: "文件名")
            b.createdAt = 0
            return .object([
                "book": try enc(b),
                "written": try JsonValue.parse(try RulePack.write(b)),
            ])
        case "ruleExcerpt":
            return .string(RuleLibrary.excerpt(Book(id: "b", text: try at(x, "text")), topics: try at(x, "topics"), tokens: intVal(x, "tokens")))
        case "ruleSearch":
            let lib = Library(module: nil, books: try at(x, "books"))
            return .object([
                "found": .string(lib.searchRules(try at(x, "query"), limit: 3)),
                "lore": .string(lib.searchLore(try at(x, "query"), limit: 3)),
                "outlines": try enc(lib.rules.map(\.outline)),
                "dice": lib.check.map { .string($0.dice) } ?? .null,
            ])

        case "mapCell":
            let c = try Cell.parse(x.stringValue ?? "")
            return .object(["x": .number(Double(c.x)), "y": .number(Double(c.y)), "name": .string(c.description)])
        case "mapDistance":
            return .number(Double(MapGrid.distance(try spot(x, "a"), try spot(x, "b"), intVal(x, "sizeA", fallback: 1), intVal(x, "sizeB", fallback: 1))))
        case "mapPath":
            guard let p = try grid(x).path(try spot(x, "from"), try spot(x, "to"), size: intVal(x, "size", fallback: 1), blocked: try spots(x, "blocked"), occupied: try spots(x, "occupied")) else { return .null }
            return .object(["cost": .number(Double(p.cost)), "cells": named(p.cells)])
        case "mapReach":
            return named(try grid(x).reach(try spot(x, "from"), intVal(x, "budget"), size: intVal(x, "size", fallback: 1), blocked: try spots(x, "blocked"), occupied: try spots(x, "occupied")))
        case "mapSees": return .bool(try grid(x).sees(try spot(x, "a"), try spot(x, "b")))
        case "mapView": return named(try grid(x).view(try spot(x, "at"), size: intVal(x, "size", fallback: 1), range: try opt(x, "range")))
        case "mapArea":
            let toward: String? = try opt(x, "toward")
            return named(try grid(x).area(try at(x, "shape"), try spot(x, "origin"), intVal(x, "length"), toward: try toward.map { try Cell.parse($0) }))
        case "mapPlan": return try enc(try MapPlan(x).build())

        case "deskTable":
            let t = try RandomTable.parse(try at(x, "text"), deck: try at(x, "deck"))
            return .object(["dice": .string(t.dice), "rows": try enc(t.rows), "text": .string(t.toText())])
        case "deskDraw":
            let d = try RandomTable.parse(try at(x, "text"), deck: try at(x, "deck")).draw(try at(x, "drawn"), rng: rng)
            return .object([
                "text": .string(d.text), "left": d.left.map { .number(Double($0)) } ?? .null,
                "shuffled": .bool(d.shuffled), "total": d.roll.map { .number(Double($0.total)) } ?? .null,
            ])
        case "deskMeet":
            guard let v = Desk.meet(try at(x, "a"), try at(x, "b")) else { return .null }
            return try enc(v)
        case "deskState":
            let s = GameLog.replay(base: [], log: Privacy.logForDevice(try at(x, "log"), viewer: try at(x, "viewer")))
            let clocks = s.clocks.map { p in "\(p.value.title) \(p.value.filled)/\(p.value.size)\(p.vis == .kp ? " kp" : "")" }
            return .object([
                "clocks": try enc(clocks), "pins": try enc(s.pins.map(\.value.id)), "links": try enc(s.links.map(\.value.id)),
                "paused": .bool(s.paused), "vote": s.vote.map { .string($0.voteId) } ?? .null,
            ])
        case "deskKept":
            return try enc(Desk.kept(try at(x, "log"), from: intVal(x, "from")).map(\.seq))
        case "deskDrawn":
            return try enc(Desk.drawn(try at(x, "log"), try at(x, "table")))
        case "deskLimits":
            return .string(Desk.limits(try at(x, "lines"), try at(x, "veils")))

        case "banterAliases": return try enc(Banter.aliases(x.stringValue ?? ""))
        case "banterCalled":
            let mates: [[String]] = try at(x, "mates")
            return try enc(Banter.called(mates.map { (id: $0[0], name: $0[1]) }, said: try at(x, "said")))
        case "banterWaiting":
            return try enc(Banter.waiting(try at(x, "mates"), speakers: try at(x, "speakers"), count: intVal(x, "count")))
        case "banterSilent": return .bool(Banter.silent(x.stringValue ?? ""))
        case "banterQuiet":
            return try enc(Banter.quiet(try at(x, "speakers"), players: try at(x, "players")))
        case "memoryRecall":
            let made = Memories.recall(try replayed(x), try campaign(x))
            return .array(try made.map { e -> JsonValue in
                guard case .memory(let b) = e.kind else { throw CocError("不是回忆") }
                return .object(["id": .string(b.memory.id), "vis": try enc(e.vis)])
            })
        case "memoryMerge":
            let kept = Memories.merge(try campaign(x).memories, try replayed(x))
            return .array(kept.map { JsonValue.string(Memories.line($0)) })
        case "persona": return .string(try dec(x, as: Persona.self).describe())
        case "ledgerState": return try ledgerState(x)
        case "mapLook":
            let map: BattleMap = try at(x, "map")
            let tokens: [MapToken] = try at(x, "tokens")
            let s = MapState(map: map, tokens: tokens, explored: CellSet.encode(map.width, map.height) { _ in false }).look()
            let cells = (0..<(map.width * map.height)).map { Cell($0 % map.width, $0 / map.width) }
            return .object([
                "visible": named(cells.filter { s.isVisible($0) }), "text": .string(MapRules.describe(s, kp: true)),
                "public": .string(MapRules.describe(s.publicView(), kp: false)),
            ])
        case "speechOf":
            let line = Speech.of(try at(x, "event"), seats: try at(x, "seats"))
            return try line.map { try enc($0) } ?? .null
        case "speechSplit": return try enc(Speech.split(try at(x, "text"), max: intVal(x, "max", fallback: 120)))
        case "speechPitch": return .number(Double(Speech.pitch(x.stringValue ?? "")))
        case "journeyClock":
            let hours = intVal(x, "hours")
            return .string("\(Journey.clock(hours))，\(Journey.span(hours))")
        case "journeyWay":
            let routes: [RegionRoute] = try at(x, "routes")
            guard let way = Journey.way(routes, from: try at(x, "from"), to: try at(x, "to")) else { return .null }
            return .array(way.map { JsonValue.string("\($0.route.id)→\($0.to)") })
        case "journeyHeal":
            let healed = try Journey.heal(try at(x, "character"), try at(x, "status"), days: intVal(x, "days"), rng: rng)
            return .object(["set": try enc(healed.set), "note": .string(healed.note)])
        case "journeyState": return try journeyState(x)
        case "boost":
            let system = try at(x, "system", as: RuleSystem.self)
            return .array(try replayed(x).boosts.map { p in JsonValue.string(p.value.text(system) { $0 }) })
        case "splitScope":
            let s = GameLog.replay(base: try at(x, "seats"), log: try at(x, "log"))
            return try enc(Party.scoped(s, try at(x, "event"), by: try at(x, "by")).vis)
        case "splitState":
            let s = GameLog.replay(base: try at(x, "seats"), log: Privacy.logForDevice(try at(x, "log"), viewer: try at(x, "viewer")))
            func text(_ t: String?) -> JsonValue { t.map { JsonValue.string($0) } ?? .null }
            return .object([
                "focus": text(s.focusGroup?.title), "scene": text(s.scene?.title), "now": text(s.sceneNow?.title),
                "together": .bool(s.together("p1", "p2")), "stayed": .number(Double(Party.stayed(s.events))),
                "seqs": try enc(s.events.map(\.seq)),
            ])
        case "rulingState":
            let s = GameLog.replay(base: [], log: Privacy.logForDevice(try at(x, "log"), viewer: try at(x, "viewer")))
            return .object([
                "rulings": try enc(s.rulings.map(\.body.rulingId)), "notes": try enc(s.rulingNotes.keys.sorted()),
                "rules": try enc(s.houseRules.map(\.text)), "text": try enc(s.events.map { Prompts.eventText($0, seats: []) }),
            ])
        case "paceForKp": return .string(try dec(x, as: Pace.self).forKp())

        case "replay":
            let seats: [Seat] = try at(x, "seats")
            let log: [GameEvent] = try at(x, "log")
            let viewer: String = try at(x, "viewer")
            return try enc(GameLog.replay(base: seats, log: GameLog.visible(log, viewer: viewer)))
        case "visibleSeqs":
            let log: [GameEvent] = try at(x, "log")
            let viewer: String = try at(x, "viewer")
            return try enc(GameLog.visible(log, viewer: viewer).map(\.seq))
        case "logFor":
            let log: [GameEvent] = try at(x, "log")
            let viewer: String = try at(x, "viewer")
            return try enc(Privacy.logForDevice(log, viewer: viewer, after: intVal(x, "after")))

        default:
            throw CocError("未实现的用例函数：\(fn)")
        }
    }

    private func missing(_ e: JsonValue?) -> Bool {
        guard let e else { return true }
        return e.isNull
    }

    private func diff(_ want: JsonValue?, _ got: JsonValue?, path: String) -> String? {
        func show(_ v: JsonValue?) -> String {
            guard let v else { return "nil" }
            let s = (try? JsonCodec.encodeString(v)) ?? String(describing: v)
            return String(s.prefix(200))
        }
        let wrong = "\(path): 应为 \(show(want))，实际 \(show(got))"
        if missing(want) && missing(got) { return nil }
        if missing(want) || missing(got) { return wrong }
        guard let w = want, let g = got else { return wrong }
        switch (w, g) {
        case (.object(let wo), .object(let go)):
            let keys = Array(Set(wo.keys).union(go.keys)).sorted()
            for k in keys {
                if let d = diff(wo[k], go[k], path: "\(path).\(k)") { return d }
            }
            return nil
        case (.array(let wa), .array(let ga)):
            if wa.count != ga.count { return wrong }
            for i in wa.indices {
                if let d = diff(wa[i], ga[i], path: "\(path)[\(i)]") { return d }
            }
            return nil
        case (.string(let ws), .string(let gs)):
            return ws == gs ? nil : wrong
        case (.bool(let wb), .bool(let gb)):
            return wb == gb ? nil : wrong
        case (.number(let wn), .number(let gn)):
            if wn == gn { return nil }
            if wn.truncatingRemainder(dividingBy: 1.0) != 0.0 && abs(wn - gn) < 1e-6 { return nil }
            return wrong
        default:
            return wrong
        }
    }

    private func matches(_ file: String) throws {
        let url = specDir.appendingPathComponent("\(file).json")
        let data = try Data(contentsOf: url)
        let root = try OrderedJson.parse(data)
        guard let cases = root.arrayValue, !cases.isEmpty else {
            XCTFail("\(file).json 没有用例")
            return
        }
        var failures: [String] = []
        for oc in cases {
            guard let fn = oc["fn"]?.stringValue, let ox = oc["in"] else { continue }
            let c = oc.toJsonValue()
            let input = ox.toJsonValue()
            let rolls: [[Int]] = (try? c["rolls"]?.decode([[Int]].self)) ?? []
            var used = 0
            var rollMismatch: String?
            let rng: Rng = { sides in
                if used >= rolls.count {
                    rollMismatch = "掷骰次数比标准多（需要 D\(sides)）"
                    return 1
                }
                let pair = rolls[used]
                used += 1
                if pair[0] != sides {
                    rollMismatch = "第 \(used) 次应掷 D\(pair[0])，实际 D\(sides)"
                }
                return pair[1]
            }
            var errMsg: String?
            var got: JsonValue = .null
            do {
                let raw = try runFn(fn, input, ox, rng)
                let serialized = try JsonCodec.encodeString(raw)
                let masked = Rx.replace(Self.uuidRx, in: serialized, with: "<id>")
                got = try JsonValue.parse(masked)
            } catch let e as CocError {
                errMsg = e.message
            } catch {
                failures.append("\(fn) -> 异常 \(error)")
                continue
            }
            if let rollMismatch {
                failures.append("\(fn) -> \(rollMismatch)")
                continue
            }
            if used != rolls.count {
                failures.append("\(fn) -> 掷了 \(used) 次，应为 \(rolls.count) 次")
                continue
            }
            if let wantErr = c["error"]?.stringValue {
                if errMsg != wantErr {
                    failures.append("\(fn) -> 应报错“\(wantErr)”，实际“\(errMsg ?? "未报错")”")
                }
            } else if let errMsg {
                failures.append("\(fn) -> 意外报错：\(errMsg)")
            } else if let d = diff(c["out"], got, path: "$") {
                let inStr = String(((try? JsonCodec.encodeString(input)) ?? "").prefix(140))
                failures.append("\(fn) \(inStr)\n    \(d)")
            }
        }
        if !failures.isEmpty {
            let msg = "\(file).json: \(failures.count)/\(cases.count) 条不一致：\n" + failures.prefix(12).joined(separator: "\n")
            print(msg)
            fflush(stdout)
            XCTFail(msg)
        }
    }

    func testDice() throws { try matches("dice") }
    func testRules() throws { try matches("rules") }
    func testSkills() throws { try matches("skills") }
    func testCharacter() throws { try matches("character") }
    func testChargen() throws { try matches("chargen") }
    func testRetrieval() throws { try matches("retrieval") }
    func testImporting() throws { try matches("import") }
    func testEvents() throws { try matches("events") }
    func testThinking() throws { try matches("thinking") }
    func testRpg() throws { try matches("rpg") }
    func testUpdate() throws { try matches("update") }
    func testIdeas() throws { try matches("ideas") }
    func testBag() throws { try matches("bag") }
    func testMap() throws { try matches("map") }
    func testDesk() throws { try matches("desk") }
    func testBanter() throws { try matches("banter") }
    func testRulings() throws { try matches("rulings") }
    func testSplit() throws { try matches("split") }
    func testMemories() throws { try matches("memories") }
    func testWorld() throws { try matches("world") }
    func testScene() throws { try matches("scene") }
    func testJourney() throws { try matches("journey") }
    func testSpeech() throws { try matches("speech") }
}
