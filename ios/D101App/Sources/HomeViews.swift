import SwiftUI
import UniformTypeIdentifiers
import D101Core

struct HomeGamesView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.colorScheme) private var scheme
    @State private var showNewGame = false
    @State private var showNewCampaign = false
    @State private var editingCampaign: Campaign?
    @State private var exportItem: ShareFile?
    @State private var showFileImporter = false

    private var theme: D101Theme { D101Theme.palette(for: app.prefs.theme, scheme: scheme) }
    private var games: [Game] { _ = app.storeVersion; return app.store.games() }
    private var campaigns: [Campaign] { _ = app.storeVersion; return app.store.campaigns() }

    var body: some View {
        NavigationStack {
            List {
                if let release = app.updater.notice {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("D101 \(release.version) 可以更新了。")
                                .font(.subheadline.weight(.medium))
                            HStack(spacing: 12) {
                                Button("查看更新") {
                                    app.updatePrompt = release
                                }
                                .buttonStyle(.borderedProminent)
                                Button("忽略这个版本") {
                                    app.updater.skip(release)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if games.isEmpty {
                    Section {
                        VStack(spacing: 12) {
                            Image(systemName: "dice.fill")
                                .font(.system(size: 44))
                                .foregroundColor(theme.accent)
                            Text("还没有存档")
                                .font(.headline)
                            Text("点击右上角“新开一局”，或先载入示例体验跑团。")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            HStack(spacing: 12) {
                                Button("载入 COC7 示例") { loadSample(.coc7) }
                                    .buttonStyle(.borderedProminent)
                                Button("加入房间") { app.showJoinSheet = true }
                                    .buttonStyle(.bordered)
                            }
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                } else {
                    Section("我的存档") {
                        ForEach(games) { g in
                            Button {
                                app.openGame(g.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(g.title).font(.headline).foregroundColor(.primary)
                                        Spacer()
                                        Text(RpgSystem.shortLabel(g.system))
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(theme.accent.opacity(0.18), in: Capsule())
                                            .foregroundColor(theme.accent)
                                    }
                                    let invs = g.seats.filter { $0.id != Seat.kp }.map(\.displayName).joined(separator: "、")
                                    if !invs.isEmpty {
                                        Text(invs).font(.subheadline).foregroundColor(.secondary).lineLimit(1)
                                    }
                                    Text(formatDate(g.updatedAt))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 2)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    try? app.store.deleteGame(g.id)
                                    app.refresh()
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                Button {
                                    exportGame(g)
                                } label: {
                                    Label("导出", systemImage: "square.and.arrow.up")
                                }
                                .tint(.blue)
                            }
                        }
                    }
                }

                Section("战役（跨模组延续）") {
                    if campaigns.isEmpty {
                        Button {
                            showNewCampaign = true
                        } label: {
                            Label("新建战役档案", systemImage: "books.vertical")
                        }
                    } else {
                        ForEach(campaigns) { camp in
                            Button {
                                editingCampaign = camp
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(camp.title).font(.headline).foregroundColor(.primary)
                                        Spacer()
                                        Text(RpgSystem.shortLabel(camp.system))
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                    Text("事实 \(camp.facts.count) · 关系 \(camp.relations.count) · 线索 \(camp.openClues.count)\(camp.memories.map { " · 共同回忆 \($0.count)" } ?? "")")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    try? app.store.deleteCampaign(camp.id)
                                    app.refresh()
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                        Button {
                            showNewCampaign = true
                        } label: {
                            Label("新建战役", systemImage: "plus")
                        }
                    }
                }

                Section("快捷操作") {
                    Button {
                        app.showJoinSheet = true
                    } label: {
                        Label("加入局域网房间", systemImage: "wifi")
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("导入备份或文件", systemImage: "square.and.arrow.down")
                    }
                    Menu {
                        Button("COC7 示例（含《青潮公馆》）") { loadSample(.coc7) }
                        Button("D&D 5e 示例") { loadSample(.dnd5e) }
                        Button("赛博朋克 RED 示例") { loadSample(.cpred) }
                    } label: {
                        Label("载入示例角色与模组", systemImage: "sparkles")
                    }
                }
            }
            .navigationTitle("D101")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showNewGame = true
                    } label: {
                        Label("新开一局", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showNewGame) {
                NewGameView()
                    .environmentObject(app)
            }
            .sheet(isPresented: $showNewCampaign) {
                CampaignEditorView(initial: nil)
                    .environmentObject(app)
            }
            .sheet(item: $editingCampaign) { camp in
                CampaignEditorView(initial: camp)
                    .environmentObject(app)
            }
            .sheet(item: $exportItem) { item in
                ShareSheet(items: [item.url])
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.data, .zip, .json, .plainText, .pdf, .png]) { result in
                if case .success(let url) = result {
                    app.handleIncomingUrl(url)
                }
            }
        }
    }

    private func loadSample(_ sys: RuleSystem) {
        do {
            try app.store.loadSamples(sys)
            app.refresh()
            app.toastMessage = "已载入 \(RpgSystem.shortLabel(sys)) 示例"
        } catch {
            app.showError(error)
        }
    }

    private func exportGame(_ g: Game) {
        do {
            let data = try Backup.export(app.store, gameId: g.id)
            let safe = g.title.replacingOccurrences(of: "/", with: "_")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("D101-\(safe).zip")
            try data.write(to: url)
            exportItem = ShareFile(url: url)
        } catch {
            app.showError(error)
        }
    }

    private func formatDate(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }
}

struct NewGameView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var system: RuleSystem = .coc7
    @State private var kpIsAi = true
    @State private var selectedChars: [String: Control] = [:]
    @State private var remoteSlots = 0
    @State private var moduleId: String?
    @State private var bookIds = Set<String>()
    @State private var campaignId: String?
    @State private var house = ""
    @State private var lines = ""
    @State private var veils = ""
    @State private var pace = Pace()

    private var matchingChars: [D101Core.Character] {
        app.store.characters().filter { $0.system == system }
    }
    private var modules: [Book] {
        app.store.books().filter { $0.role == .module && ($0.system == nil || $0.system == system) }
    }
    private var otherBooks: [Book] {
        app.store.books().filter { $0.role != .module && ($0.system == nil || $0.system == system) }
    }
    private var campaigns: [Campaign] {
        app.store.campaigns().filter { $0.system == system }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本设置") {
                    TextField("存档名称（留空自动命名）", text: $title)
                    Picker("规则", selection: $system) {
                        ForEach(RuleSystem.allCases, id: \.self) { sys in
                            Text(RpgSystem.label(sys)).tag(sys)
                        }
                    }
                    .onChange(of: system) { _ in
                        selectedChars.removeAll()
                        moduleId = nil
                        bookIds.removeAll()
                        campaignId = nil
                    }
                    Toggle("由 AI 担任主持人（KP）", isOn: $kpIsAi)
                    Stepper("预留局域网空位：\(remoteSlots)", value: $remoteSlots, in: 0...6)
                }

                Section("参战角色（点选加入）") {
                    if matchingChars.isEmpty {
                        Text("当前规则下还没有角色卡，请先去“角色卡”页创建或载入示例。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(matchingChars, id: \.id) { ch in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(ch.name)
                                    if !ch.occupation.isEmpty {
                                        Text(ch.occupation).font(.caption).foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                if let ctrl = selectedChars[ch.id] {
                                    Picker("", selection: Binding(
                                        get: { ctrl },
                                        set: { selectedChars[ch.id] = $0 }
                                    )) {
                                        Text("真人").tag(Control.local)
                                        Text("AI 队友").tag(Control.ai)
                                    }
                                    .labelsHidden()
                                    .frame(width: 96)
                                    Button {
                                        selectedChars.removeValue(forKey: ch.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Button("加入") {
                                        selectedChars[ch.id] = .local
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }

                Section("模组与资料（可选）") {
                    if !campaigns.isEmpty {
                        Picker("归属战役", selection: $campaignId) {
                            Text("独立单团").tag(String?.none)
                            ForEach(campaigns) { c in
                                Text(c.title).tag(Optional(c.id))
                            }
                        }
                    }
                    Picker("模组", selection: $moduleId) {
                        Text("即兴创作（不使用模组）").tag(String?.none)
                        ForEach(modules) { m in
                            Text(m.title).tag(Optional(m.id))
                        }
                    }
                    ForEach(otherBooks) { b in
                        Toggle(isOn: Binding(
                            get: { bookIds.contains(b.id) },
                            set: { if $0 { bookIds.insert(b.id) } else { bookIds.remove(b.id) } }
                        )) {
                            HStack {
                                Text(b.title)
                                Text(b.role == .rules ? "规则书" : "故事书")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }

                Section("给 AI 的额外要求（可选）") {
                    TextEditor(text: $house)
                        .frame(minHeight: 80)
                }

                PaceSection(pace: $pace, note: "大家先说好怎么玩。开局后可以在“本局设置”里修改。")
                SafetyLimitsSection(lines: $lines, veils: $veils)
            }
            .navigationTitle("新开一局")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开局") { createGame() }
                        .disabled(selectedChars.isEmpty && remoteSlots == 0)
                }
            }
        }
    }

    private func createGame() {
        var seats: [Seat] = [Seat(id: Seat.kp, name: "KP", control: kpIsAi ? .ai : .local)]
        var idx = 1
        for (cid, ctrl) in selectedChars.sorted(by: { $0.key < $1.key }) {
            guard let ch = app.store.character(cid) else { continue }
            seats.append(Seat(id: "p\(idx)", name: ctrl == .ai ? "AI" : ch.name, control: ctrl, character: ch))
            idx += 1
        }
        for i in 0..<remoteSlots {
            seats.append(Seat(id: "p\(idx)", name: "空位 \(i + 1)", control: .remote, character: nil))
            idx += 1
        }
        let modTitle = moduleId.flatMap { app.store.book($0)?.title }
        let finalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (modTitle ?? "\(RpgSystem.shortLabel(system)) 新团")
            : title.trimmingCharacters(in: .whitespacesAndNewlines)
        func limit(_ s: String) -> String? {
            let t = String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
            return t.isEmpty ? nil : t
        }
        let game = Game(
            id: CocChars.newId(),
            title: String(finalTitle.prefix(60)),
            seats: seats,
            moduleId: moduleId,
            bookIds: Array(bookIds),
            house: house.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: Store.nowMs(),
            updatedAt: Store.nowMs(),
            system: system,
            campaignId: campaignId,
            lines: limit(lines),
            veils: limit(veils),
            pace: pace == Pace() ? nil : pace
        )
        do {
            try app.store.save(game)
            app.refresh()
            dismiss()
            app.openGame(game.id)
        } catch {
            app.showError(error)
        }
    }
}

struct JoinRoomView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let prefill: RoomLink?

    @State private var host = ""
    @State private var port = "38917"
    @State private var code = ""
    @State private var name = UIDevice.current.name
    @State private var discovered: [DiscoveredRoom] = []
    @State private var scanner: RoomScanner?
    @State private var showQr = false

    var body: some View {
        NavigationStack {
            Form {
                if !discovered.isEmpty {
                    Section("附近房间（点击填入）") {
                        ForEach(discovered) { r in
                            Button {
                                host = r.host
                                port = String(r.port)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(r.title).foregroundColor(.primary)
                                        Text("\(r.host):\(r.port) · \(RpgSystem.shortLabel(r.system))")
                                            .font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("空位 \(r.open)").font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("房间信息") {
                    TextField("房主地址（IP 或主机名）", text: $host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("端口", text: $port)
                        .keyboardType(.numberPad)
                    TextField("6 位房间码", text: $code)
                        .keyboardType(.numberPad)
                    TextField("你的昵称", text: $name)
                }

                Section {
                    Button {
                        showQr = true
                    } label: {
                        Label("扫描房间二维码", systemImage: "qrcode.viewfinder")
                    }
                    Button {
                        if let text = UIPasteboard.general.string, let link = RoomLink.parse(text) {
                            host = link.host
                            port = String(link.port)
                            code = link.code
                        } else {
                            app.alertMessage = "剪贴板里没有有效的房间链接（aicoc://join?...）"
                        }
                    } label: {
                        Label("从剪贴板粘贴房间链接", systemImage: "doc.on.clipboard")
                    }
                }
            }
            .navigationTitle("加入房间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("连接") { connect() }
                        .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let p = prefill {
                    host = p.host; port = String(p.port); code = p.code
                } else if let last = app.store.setting("lastRoom", as: JoinInfo.self) {
                    host = last.host; port = String(last.port); name = last.name
                }
                let s = RoomScanner { rooms in
                    discovered = rooms
                }
                s.start()
                scanner = s
            }
            .onDisappear {
                scanner?.stop()
                scanner = nil
            }
            .sheet(isPresented: $showQr) {
                QrScannerView { scanned in
                    showQr = false
                    if let link = RoomLink.parse(scanned) {
                        host = link.host; port = String(link.port); code = link.code
                    } else {
                        app.alertMessage = "未识别到 D101 房间二维码"
                    }
                }
            }
        }
    }

    private func connect() {
        let cleanHost = Dice.address(host)
        let p = Int(port.trimmingCharacters(in: .whitespaces)) ?? 38917
        let info = JoinInfo(host: cleanHost, port: max(1, min(65535, p)), code: code.trimmingCharacters(in: .whitespaces), name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "玩家" : name.trimmingCharacters(in: .whitespaces))
        app.joinRoom(info)
    }
}

struct CampaignEditorView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let initial: Campaign?

    @State private var title = ""
    @State private var system: RuleSystem = .coc7
    @State private var factsText = ""
    @State private var relsText = ""
    @State private var cluesText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("基本") {
                    TextField("战役名称", text: $title)
                    if initial == nil {
                        Picker("规则", selection: $system) {
                            ForEach(RuleSystem.allCases, id: \.self) { sys in
                                Text(RpgSystem.shortLabel(sys)).tag(sys)
                            }
                        }
                    }
                }
                Section("已知事实（每行一条）") {
                    TextEditor(text: $factsText).frame(minHeight: 80)
                }
                Section("人物关系（每行一条）") {
                    TextEditor(text: $relsText).frame(minHeight: 70)
                }
                Section("遗留线索（每行一条）") {
                    TextEditor(text: $cluesText).frame(minHeight: 70)
                }
            }
            .navigationTitle(initial == nil ? "新建战役" : "编辑战役")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        func lines(_ s: String) -> [String] {
                            s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        }
                        let now = Store.nowMs()
                        // 以原来的为底，这一页没有列出的回忆、后果和结局不能丢
                        var c = initial ?? Campaign(id: CocChars.newId(), createdAt: now, system: system)
                        c.title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
                        c.facts = lines(factsText)
                        c.relations = lines(relsText)
                        c.openClues = lines(cluesText)
                        c.updatedAt = now
                        do {
                            try app.store.save(c)
                            app.refresh()
                            dismiss()
                        } catch { app.showError(error) }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let c = initial {
                    title = c.title
                    system = c.system
                    factsText = c.facts.joined(separator: "\n")
                    relsText = c.relations.joined(separator: "\n")
                    cluesText = c.openClues.joined(separator: "\n")
                }
            }
        }
    }
}
