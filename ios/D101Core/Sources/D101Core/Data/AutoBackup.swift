import Foundation

public struct BackupFile: Equatable, Identifiable, Sendable {
    public let url: URL
    public let day: String
    public var id: String { day }

    public var size: Int64 {
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(vals?.fileSize ?? 0)
    }

    public var label: String {
        let parts = day.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return day }
        return "\(m)月\(d)日"
    }
}

public enum AutoBackup {
    public static let keep = 7
    private static let nameRx = Rx.make("auto-(\\d{4}-\\d{2}-\\d{2})\\.zip")

    public static func today() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date())
    }

    public static func list(_ dir: URL) -> [BackupFile] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.compactMap { url in
            let name = url.lastPathComponent
            guard let m = Rx.firstMatch(nameRx, name), Rx.range(m, in: name) == (name.startIndex..<name.endIndex),
                  let day = Rx.group(m, 1, in: name) else { return nil }
            return BackupFile(url: url, day: day)
        }.sorted { $0.day > $1.day }
    }

    @discardableResult
    public static func run(store: Store, dir: URL, today: String = today()) throws -> Bool {
        if list(dir).contains(where: { $0.day == today }) || !store.hasContent { return false }
        let data = try Backup.export(store)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent("auto-\(today).zip.tmp")
        let dst = dir.appendingPathComponent("auto-\(today).zip")
        try data.write(to: tmp, options: .atomic)
        if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
        try fm.moveItem(at: tmp, to: dst)
        for old in list(dir).dropFirst(keep) {
            try? fm.removeItem(at: old.url)
        }
        return true
    }

    public static func restore(store: Store, secrets: SecretStore, file: URL, changed: Bool = false) throws -> ImportReport {
        let data = try Data(contentsOf: file)
        let r = try Backup.import(store, file: data, onlyMissing: !changed)
        for var p in store.profiles() where !p.hasKey {
            if let k = secrets.get(p.secretId), !k.isEmpty {
                p.hasKey = true
                try store.save(p)
            }
        }
        return r
    }

    public struct Opened {
        public let store: Store
        public let notice: String?

        public init(store: Store, notice: String? = nil) {
            self.store = store
            self.notice = notice
        }
    }

    public static func open(path: URL, dir: URL, secrets: SecretStore) throws -> Opened {
        func makeStore() throws -> Store {
            let db = try SqliteDb(path: path.path)
            do {
                return try Store(db: db)
            } catch {
                db.close()
                throw error
            }
        }
        do {
            return Opened(store: try makeStore(), notice: nil)
        } catch let e as SqliteError {
            guard e.isDamaged, !list(dir).isEmpty else { throw e }
            let fm = FileManager.default
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyyMMdd-HHmmss"
            let keptBase = path.path + ".damaged-\(fmt.string(from: Date()))"
            let suffixes = ["", "-wal", "-shm", "-journal"]
            for s in suffixes {
                let from = path.path + s
                if fm.fileExists(atPath: from) {
                    try? fm.moveItem(atPath: from, toPath: keptBase + s)
                }
            }
            var fresh: Store?
            do {
                let s = try makeStore()
                fresh = s
                for b in list(dir) {
                    if (try? restore(store: s, secrets: secrets, file: b.url)) != nil {
                        return Opened(store: s, notice: "数据文件已损坏，已用 \(b.label) 的自动备份恢复。那之后的内容和偏好设置需要重新填写。")
                    }
                }
            } catch {}
            fresh?.close()
            for s in suffixes {
                try? fm.removeItem(atPath: path.path + s)
                let kept = keptBase + s
                if fm.fileExists(atPath: kept) {
                    try? fm.moveItem(atPath: kept, toPath: path.path + s)
                }
            }
            throw e
        }
    }
}
