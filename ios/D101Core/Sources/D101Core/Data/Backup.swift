import Foundation

public struct ImportReport: Equatable, Sendable {
    public let added: Int
    public let copied: Int
    public let skipped: Int
    public init(added: Int, copied: Int, skipped: Int) {
        self.added = added; self.copied = copied; self.skipped = skipped
    }
}

/// 备份文件（aicoc-backup v2），与 Windows/Android 通用，兼容导入 v1。不含 API 密钥与房间凭证。
public enum Backup {
    public static let format = "aicoc-backup"
    private static let fileName = "backup.json"
    private static let maxSize = 256 * 1024 * 1024

    private struct CharacterRow: Codable {
        let id: String
        let character: Character
        let updatedAt: Int64
    }

    private struct Payload: Codable {
        let format: String
        let version: Int
        var characters: [CharacterRow] = []
        var books: [Book] = []
        var campaigns: [Campaign] = []
        var games: [Game] = []
        var events: [[String: JsonValue]] = []
        var profiles: [LlmProfile] = []
        var notes: [String: String] = [:]
        var worldNotes: [String: WorldNotes] = [:]
        /// 随机表与牌堆；旧版导入时会忽略
        var tables: [RandomTable] = []

        init(format: String, version: Int, characters: [CharacterRow] = [], books: [Book] = [], campaigns: [Campaign] = [], games: [Game] = [], events: [[String: JsonValue]] = [], profiles: [LlmProfile] = [], notes: [String: String] = [:], worldNotes: [String: WorldNotes] = [:], tables: [RandomTable] = []) {
            self.format = format; self.version = version; self.characters = characters; self.books = books
            self.campaigns = campaigns; self.games = games; self.events = events; self.profiles = profiles
            self.notes = notes; self.worldNotes = worldNotes; self.tables = tables
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            format = try c.decode(String.self, forKey: .format)
            version = try c.decode(Int.self, forKey: .version)
            characters = try c.decodeIfPresent([CharacterRow].self, forKey: .characters) ?? []
            books = try c.decodeIfPresent([Book].self, forKey: .books) ?? []
            campaigns = try c.decodeIfPresent([Campaign].self, forKey: .campaigns) ?? []
            games = try c.decodeIfPresent([Game].self, forKey: .games) ?? []
            events = try c.decodeIfPresent([[String: JsonValue]].self, forKey: .events) ?? []
            profiles = try c.decodeIfPresent([LlmProfile].self, forKey: .profiles) ?? []
            notes = try c.decodeIfPresent([String: String].self, forKey: .notes) ?? [:]
            worldNotes = try c.decodeIfPresent([String: WorldNotes].self, forKey: .worldNotes) ?? [:]
            tables = try c.decodeIfPresent([RandomTable].self, forKey: .tables) ?? []
        }
    }

    private static func extOfMime(_ mime: String) -> String {
        switch mime.lowercased() {
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        default: return "jpg"
        }
    }

    private static func mimeOfExt(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        default: return "image/jpeg"
        }
    }

    public static func export(_ store: Store, gameId: String? = nil) throws -> Data {
        let games: [Game]
        if let gameId {
            guard let g = store.game(gameId) else { throw CocError("找不到这个存档") }
            games = [g]
        } else {
            games = store.games()
        }
        var neededBooks = Set<String>()
        var neededCamps = Set<String>()
        for g in games {
            if let mid = g.moduleId { neededBooks.insert(mid) }
            for bid in g.bookIds { neededBooks.insert(bid) }
            if let cid = g.campaignId { neededCamps.insert(cid) }
        }
        var assets: [String: Data] = [:]
        var notes: [String: String] = [:]
        var worlds: [String: WorldNotes] = [:]
        for g in games {
            if let n = store.setting("notes:\(g.id)", as: String.self), !n.isEmpty { notes[g.id] = n }
            if let w = store.setting("world:\(g.id)", as: WorldNotes.self), !w.npcs.isEmpty || !w.places.isEmpty { worlds[g.id] = w }
        }
        var eventObjs: [[String: JsonValue]] = []
        for g in games {
            for e in store.log(g.id) {
                var obj = try JsonValue.from(e).objectValue ?? [:]
                obj["gameId"] = .string(g.id)
                if case .handout(let h) = e.kind, h.image.lowercased().hasPrefix("data:image/"),
                   let range = h.image.range(of: ";base64,", options: .caseInsensitive) {
                    let mimeStart = h.image.index(h.image.startIndex, offsetBy: 5)
                    let mime = String(h.image[mimeStart..<range.lowerBound])
                    let b64 = String(h.image[range.upperBound...])
                    let path = "handouts/\(h.handoutId).\(extOfMime(mime))"
                    if let raw = Data(base64Encoded: b64) {
                        assets[path] = raw
                        obj["image"] = .string("zip:\(path)")
                    }
                }
                eventObjs.append(obj)
            }
        }
        let chars = gameId == nil ? store.characterRows().map { CharacterRow(id: $0.value.id, character: $0.value, updatedAt: $0.updated) } : []
        let books = store.books().filter { gameId == nil || neededBooks.contains($0.id) }
        let camps = store.campaigns().filter { gameId == nil || neededCamps.contains($0.id) }
        let profiles: [LlmProfile] = gameId == nil ? store.profiles().map { var c = $0; c.hasKey = false; return c } : []
        let tables = store.tables().filter { t in gameId == nil || games.contains { ($0.tableIds ?? []).contains(t.id) } }
        let payload = Payload(format: format, version: 2, characters: chars, books: books, campaigns: camps, games: games, events: eventObjs, profiles: profiles, notes: notes, worldNotes: worlds, tables: tables)
        let jsonBytes = try JsonCodec.encode(payload)
        var entries = [ZipUtil.Entry(name: fileName, data: jsonBytes)]
        for (path, data) in assets.sorted(by: { $0.key < $1.key }) {
            entries.append(ZipUtil.Entry(name: path, data: data))
        }
        return try ZipUtil.zip(entries)
    }

    public static func isBackup(_ file: Data) -> Bool {
        guard file.count >= 22 else { return false }
        guard let map = try? ZipUtil.unzip(file, maxEntrySize: 1024 * 1024, maxTotalSize: 1024 * 1024, filter: { $0 == fileName }),
              let data = map[fileName] else { return false }
        let snippet = String(data: data.prefix(4096), encoding: .utf8) ?? ""
        return snippet.contains("\"\(format)\"")
    }

    public static func `import`(_ store: Store, file: Data, onlyMissing: Bool = false) throws -> ImportReport {
        func bad() -> CocError { CocError("这不是本软件导出的备份，或文件已损坏") }
        let files: [String: Data]
        do {
            files = try ZipUtil.unzip(file, maxEntrySize: maxSize, maxTotalSize: maxSize) {
                $0 == fileName || $0.hasPrefix("handouts/")
            }
        } catch {
            throw bad()
        }
        guard let bodyData = files[fileName] else { throw bad() }
        let data: Payload
        do {
            data = try JsonCodec.decode(Payload.self, from: bodyData)
            if data.format != format || (data.version != 1 && data.version != 2) { throw bad() }
            for row in data.characters { _ = try row.character.validated() }
            for t in data.tables { try t.checked() }
            for g in data.games {
                for s in g.seats { if let ch = s.character { _ = try ch.validated() } }
            }
        } catch let e as CocError {
            throw e
        } catch {
            throw bad()
        }

        var groupedEvents: [String: [GameEvent]] = [:]
        do {
            for var obj in data.events {
                if obj["type"]?.stringValue == "handout", let img = obj["image"]?.stringValue, img.hasPrefix("zip:") {
                    let path = String(img.dropFirst(4))
                    if let bytes = files[path] {
                        obj["image"] = .string("data:\(mimeOfExt(path));base64,\(bytes.base64EncodedString())")
                    }
                }
                guard let gid = obj["gameId"]?.stringValue else { throw CocError("备份里的游戏记录已损坏") }
                let ev = try JsonValue.object(obj).decode(GameEvent.self)
                groupedEvents[gid, default: []].append(ev)
            }
        } catch {
            throw CocError("备份里的游戏记录已损坏")
        }

        var added = 0, copied = 0, skipped = 0
        return try store.transaction {
            var cardIdMap: [String: String] = [:]
            for row in data.characters {
                var c = row.character
                c.id = row.id
                if let old = store.character(c.id) {
                    if onlyMissing || old == c {
                        skipped += 1
                    } else {
                        c.id = CocChars.newId()
                        cardIdMap[row.id] = c.id
                        c.name = String("\(c.name)（导入）".prefix(60))
                        try store.save(c, updated: row.updatedAt)
                        copied += 1
                    }
                } else {
                    try store.save(c, updated: row.updatedAt)
                    added += 1
                }
            }
            var bookIdMap: [String: String] = [:]
            for var b in data.books.reversed() {
                if let old = store.book(b.id) {
                    var normOld = old
                    normOld.createdAt = b.createdAt
                    if onlyMissing || normOld == b {
                        skipped += 1
                    } else {
                        let newId = CocChars.newId()
                        bookIdMap[b.id] = newId
                        b.id = newId
                        b.title = "\(b.title)（导入）"
                        try store.save(b)
                        copied += 1
                    }
                } else {
                    try store.save(b)
                    added += 1
                }
            }
            var campIdMap: [String: String] = [:]
            for var c in data.campaigns.reversed() {
                // 换了编号的角色，新旧编号都算在场：旧存档里仍是旧编号
                if !cardIdMap.isEmpty, let all = c.memories {
                    c.memories = all.map { m in
                        var next = m
                        next.who += m.who.compactMap { cardIdMap[$0] }
                        return next
                    }
                }
                if let old = store.campaign(c.id) {
                    var normOld = old
                    normOld.createdAt = c.createdAt
                    normOld.updatedAt = c.updatedAt
                    if onlyMissing || normOld == c {
                        skipped += 1
                    } else {
                        let newId = CocChars.newId()
                        campIdMap[c.id] = newId
                        c.id = newId
                        c.title = "\(c.title)（导入）"
                        try store.save(c, updated: c.updatedAt)
                        copied += 1
                    }
                } else {
                    try store.save(c, updated: c.updatedAt)
                    added += 1
                }
            }
            var tableIdMap: [String: String] = [:]
            for var t in data.tables.reversed() {
                if let old = store.table(t.id) {
                    var normOld = old
                    normOld.createdAt = t.createdAt
                    if onlyMissing || normOld == t {
                        skipped += 1
                    } else {
                        let newId = CocChars.newId()
                        tableIdMap[t.id] = newId
                        t.id = newId
                        t.title = "\(t.title)（导入）"
                        try store.save(t)
                        copied += 1
                    }
                } else {
                    try store.save(t)
                    added += 1
                }
            }
            for var g in data.games {
                let log = (groupedEvents[g.id] ?? []).sorted { $0.seq < $1.seq }
                let oldGame = store.game(g.id)
                let exists = oldGame != nil
                if exists && (onlyMissing || store.log(g.id).map(\.id) == log.map(\.id)) {
                    skipped += 1
                    continue
                }
                let oldId = g.id
                let id = exists ? CocChars.newId() : g.id
                g.id = id
                if exists { g.title = "\(g.title)（导入）" }
                g.moduleId = g.moduleId.map { bookIdMap[$0] ?? $0 }
                g.bookIds = g.bookIds.map { bookIdMap[$0] ?? $0 }
                g.campaignId = g.campaignId.map { campIdMap[$0] ?? $0 }
                g.tableIds = g.tableIds?.map { tableIdMap[$0] ?? $0 }
                try store.save(g, updated: g.updatedAt)
                try store.addRaw(id, log)
                if let n = data.notes[oldId], !n.isEmpty { store.setSetting("notes:\(id)", n) }
                if let w = data.worldNotes[oldId] { store.setSetting("world:\(id)", w) }
                if exists { copied += 1 } else { added += 1 }
            }
            for var p in data.profiles {
                if store.profile(p.id) != nil {
                    skipped += 1
                } else {
                    p.hasKey = false
                    try store.save(p)
                    added += 1
                }
            }
            return ImportReport(added: added, copied: copied, skipped: skipped)
        }
    }
}
