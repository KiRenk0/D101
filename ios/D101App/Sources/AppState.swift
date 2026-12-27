import Foundation
import SwiftUI
import Combine
import D101Core

@MainActor
final class AppState: ObservableObject {
    static let appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.13.0"

    let services: Services
    let updater: UpdateChecker
    let dataDir: URL
    let backupDir: URL
    let importer: Importer

    @Published var storeVersion: Int = 0
    @Published var alertMessage: String?
    @Published var toastMessage: String?
    @Published var updatePrompt: Release?
    @Published var pendingRoomLink: RoomLink?
    @Published var pendingCardImport: CardImport?
    @Published var selectedTab: Int = 0
    @Published var activeHostTable: HostTable?
    @Published var activeGuestTable: GuestTable?
    @Published var showJoinSheet: Bool = false

    private var deferredUpdatePrompt: Release?
    private var didRunStartupUpdateCheck = false
    private var updaterSub: AnyCancellable?

    init() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.dataDir = docs.appendingPathComponent("D101", isDirectory: true)
        self.backupDir = self.dataDir.appendingPathComponent("backups", isDirectory: true)
        try? fm.createDirectory(at: self.dataDir, withIntermediateDirectories: true)
        let dbPath = self.dataDir.appendingPathComponent("aicoc.db")
        let secrets = KeychainStore(service: "com.aicoc.app")

        let opened: AutoBackup.Opened
        do {
            opened = try AutoBackup.open(path: dbPath, dir: self.backupDir, secrets: secrets)
        } catch {
            // 兜底：若无法打开磁盘数据库则重建在临时路径提示用户
            let fallbackDb = try! SqliteDb(path: dbPath.path)
            opened = AutoBackup.Opened(store: try! Store(db: fallbackDb), notice: "数据库打开异常：\(error.localizedDescription)")
        }

        let llm = LlmClient(secrets: secrets)
        self.services = Services(store: opened.store, secrets: secrets, llm: llm)
        self.services.drawPicture = { await MapImages.picture($0) }
        self.updater = UpdateChecker(store: opened.store, version: Self.appVersion)
        self.importer = Importer()
        self.updaterSub = self.updater.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        if let notice = opened.notice {
            self.alertMessage = notice
        }
        self.services.store.onChange = { [weak self] in
            Task { @MainActor in
                self?.storeVersion += 1
            }
        }
        Ambient.shared.attach(opened.store)
        // 后台执行每日自动备份（不阻塞启动）
        let storeRef = opened.store
        let bDir = self.backupDir
        Task.detached(priority: .utility) {
            _ = try? AutoBackup.run(store: storeRef, dir: bDir)
        }
    }

    var store: Store { services.store }
    var prefs: Prefs { services.prefs }

    func refresh() {
        storeVersion += 1
    }

    func runStartupUpdateCheck() async {
        guard !didRunStartupUpdateCheck else { return }
        didRunStartupUpdateCheck = true
        guard let release = await updater.checkQuietly(autoUpdate: prefs.autoUpdate) else { return }
        if alertMessage != nil {
            deferredUpdatePrompt = release
        } else {
            updatePrompt = release
        }
    }

    func flushDeferredUpdatePrompt() {
        guard alertMessage == nil, let pending = deferredUpdatePrompt else { return }
        deferredUpdatePrompt = nil
        updatePrompt = pending
    }

    func showError(_ error: Error) {
        if let e = error as? CocError {
            alertMessage = e.message
        } else if let e = error as? LlmError {
            if e.kind == .aborted { return }
            alertMessage = e.message
        } else {
            alertMessage = error.localizedDescription
        }
    }

    /// 离开跑团页时，朗读和环境声都要停下。
    private func hush() {
        Voice.shared.stop()
        Ambient.shared.stop()
    }

    func openGame(_ gameId: String) {
        hush()
        do {
            activeGuestTable?.close()
            activeGuestTable = nil
            let host = try HostTable.open(services: services, gameId: gameId)
            host.onTurnFinished = { title in
                LocalNotifier.notifyIfBackground(title: title.isEmpty ? "D101" : title, body: "这一轮叙述已生成，轮到你行动。")
            }
            host.onRemoteGate = { gate in
                let label = gate.kind == .roll ? "需要你掷骰" : "是否花费幸运"
                LocalNotifier.notifyIfBackground(title: "D101 · \(label)", body: gate.text)
            }
            activeHostTable = host
        } catch {
            showError(error)
        }
    }

    func joinRoom(_ info: JoinInfo) {
        hush()
        activeHostTable?.close()
        activeHostTable = nil
        store.setSetting("lastRoom", info)
        activeGuestTable = GuestTable(services: services, info: info)
        showJoinSheet = false
    }

    func closeTable() {
        hush()
        activeHostTable?.close()
        activeHostTable = nil
        activeGuestTable?.close()
        activeGuestTable = nil
        refresh()
    }

    func handleIncomingUrl(_ url: URL) {
        if url.scheme?.lowercased() == "aicoc" {
            if let link = RoomLink.parse(url.absoluteString) {
                pendingRoomLink = link
                showJoinSheet = true
            }
            return
        }
        guard url.isFileURL else { return }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let name = url.lastPathComponent
            if Backup.isBackup(data) {
                let r = try Backup.import(store, file: data)
                refresh()
                toastMessage = "备份已导入：新增 \(r.added)，另存副本 \(r.copied)，跳过 \(r.skipped)"
                return
            }
            let ext = url.pathExtension.lowercased()
            if ext == "xlsx" || ext == "xlsm" || ext == "png" {
                let imp = try importer.card(name: name, data: data)
                if let direct = imp.direct {
                    try store.save(direct)
                    refresh()
                    toastMessage = "已导入角色卡：\(direct.name)"
                } else {
                    pendingCardImport = imp
                    selectedTab = 1
                }
                return
            }
            if ext == "json", let v = try? JsonValue.parse(Documents.decode(data)) {
                if RulePack.matches(v) {
                    let b = try RulePack.read(v, fallbackTitle: name)
                    try store.save(b)
                    refresh()
                    toastMessage = "已导入规则书：\(b.title)"
                    return
                }
                if CardPack.matches(v) {
                    let c = try CardPack.read(v)
                    try store.save(c)
                    refresh()
                    toastMessage = "已导入角色卡：\(c.name)"
                    return
                }
                if Lorebook.isLorebook(v) {
                    let b = try importer.book(name: name, data: data, role: .story)
                    try store.save(b)
                    refresh()
                    toastMessage = "已导入故事书：\(b.title)"
                    return
                }
                if Tavern.isCard(v) {
                    pendingCardImport = try importer.card(name: name, data: data)
                    selectedTab = 1
                    return
                }
            }
            let b = try importer.book(name: name, data: data, role: .module)
            try store.save(b)
            refresh()
            toastMessage = "已导入资料：\(b.title)"
        } catch {
            showError(error)
        }
    }
}
