import SwiftUI
import UniformTypeIdentifiers
import D101Core

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.openURL) private var openURL
    @State private var editingProfile: LlmProfile?
    @State private var showAddProfile = false
    @State private var exportItem: ShareFile?
    @State private var showBackupImport = false
    @State private var checkingUpdate = false

    private var profiles: [LlmProfile] { _ = app.storeVersion; return app.store.profiles() }
    private var backups: [BackupFile] { _ = app.storeVersion; return AutoBackup.list(app.backupDir) }

    var body: some View {
        NavigationStack {
            Form {
                Section("LLM 模型接口") {
                    if profiles.isEmpty {
                        Text("还没有添加接口，请点击下方添加。")
                            .font(.subheadline).foregroundColor(.secondary)
                    } else {
                        ForEach(profiles) { p in
                            Button {
                                editingProfile = p
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(p.name.isEmpty ? p.model : p.name).foregroundColor(.primary)
                                        Text("\(p.kind.rawValue) · \(p.model)").font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if p.hasKey {
                                        Image(systemName: "key.fill").font(.caption).foregroundColor(.green)
                                    }
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    app.services.secrets.delete(p.secretId)
                                    try? app.store.deleteProfile(p.id)
                                    app.refresh()
                                } label: { Label("删除", systemImage: "trash") }
                            }
                        }
                    }
                    Button {
                        showAddProfile = true
                    } label: {
                        Label("添加 LLM 接口", systemImage: "plus.circle")
                    }
                }

                Section("外观与体验") {
                    Picker("主题", selection: Binding(
                        get: { app.prefs.theme },
                        set: { var p = app.prefs; p.theme = $0; app.services.setPrefs(p); app.refresh() }
                    )) {
                        ForEach(ThemeName.allCases, id: \.self) { t in Text(t.label).tag(t) }
                    }
                    Picker("明暗模式", selection: Binding(
                        get: { app.prefs.mode },
                        set: { var p = app.prefs; p.mode = $0; app.services.setPrefs(p); app.refresh() }
                    )) {
                        ForEach(ThemeMode.allCases, id: \.self) { m in Text(m.label).tag(m) }
                    }
                    Toggle("检定时手动点击掷骰", isOn: Binding(
                        get: { app.prefs.manualRoll },
                        set: { var p = app.prefs; p.manualRoll = $0; app.services.setPrefs(p); app.refresh() }
                    ))
                    Toggle(isOn: Binding(
                        get: { app.prefs.autoMates },
                        set: { var p = app.prefs; p.autoMates = $0; app.services.setPrefs(p); app.refresh() }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("AI 队友自动跟着行动")
                            Text("AI 主持时，你发言后，被叫到名字的队友会先回应；没叫到谁时，最多一两名队友开口，也可能谁都不说。话多话少可以在每局的“节奏”里选。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                SoundSettings()

                Section("备份与恢复") {
                    Button {
                        do {
                            let data = try Backup.export(app.store)
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent("D101-backup-\(AutoBackup.today()).zip")
                            try data.write(to: url)
                            exportItem = ShareFile(url: url)
                        } catch {
                            app.showError(error)
                        }
                    } label: {
                        Label("导出全部备份（不含 API 密钥）", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        showBackupImport = true
                    } label: {
                        Label("导入备份文件", systemImage: "square.and.arrow.down")
                    }
                    if !backups.isEmpty {
                        ForEach(backups) { b in
                            Button {
                                do {
                                    let r = try AutoBackup.restore(store: app.store, secrets: app.services.secrets, file: b.url)
                                    app.refresh()
                                    app.toastMessage = "已从 \(b.label) 恢复：新增 \(r.added)，跳过 \(r.skipped)"
                                } catch {
                                    app.showError(error)
                                }
                            } label: {
                                LabeledContent("从 \(b.label) 自动备份恢复", value: ByteCountFormatter.string(fromByteCount: b.size, countStyle: .file))
                            }
                        }
                    }
                }

                Section("软件更新与关于") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("当前版本 \(app.updater.version)").font(.subheadline.weight(.medium))
                        Text(updateStatusText).font(.caption).foregroundColor(.secondary)
                    }
                    if let newest = app.updater.newest {
                        Button("查看更新") {
                            app.updatePrompt = newest
                        }
                    }
                    Button {
                        checkUpdates()
                    } label: {
                        HStack {
                            Text(checkingUpdate ? "正在检查…" : "检查更新")
                            if checkingUpdate {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(checkingUpdate)
                    Button("打开下载页") {
                        if let url = URL(string: Updater.pageUrl) { openURL(url) }
                    }
                    Toggle(isOn: Binding(
                        get: { app.prefs.autoUpdate },
                        set: { var p = app.prefs; p.autoUpdate = $0; app.services.setPrefs(p); app.refresh() }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动检查更新")
                            Text("启动时向 GitHub 查询新版本，每天最多一次。不会上传你的内容，也不会自动安装。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    Text("D101 原生 iOS 版（iOS 16+）。D&D 规则数据取自 SRD 5.1（CC-BY-4.0）。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("设置")
            .sheet(isPresented: $showAddProfile) {
                LlmProfileEditorView(initial: nil)
                    .environmentObject(app)
            }
            .sheet(item: $editingProfile) { p in
                LlmProfileEditorView(initial: p)
                    .environmentObject(app)
            }
            .sheet(item: $exportItem) { f in ShareSheet(items: [f.url]) }
            .fileImporter(isPresented: $showBackupImport, allowedContentTypes: [.zip, .data]) { res in
                if case .success(let url) = res { app.handleIncomingUrl(url) }
            }
        }
    }

    private var updateStatusText: String {
        if let newest = app.updater.newest {
            return "发现新版本 \(newest.version)。"
        }
        let at = app.updater.state.checkedAt
        if at > 0 {
            let fmt = DateFormatter()
            fmt.dateFormat = "M月d日 HH:mm"
            let time = fmt.string(from: Date(timeIntervalSince1970: Double(at) / 1000.0))
            return "已是最新版本，上次检查：\(time)"
        }
        return "还没有检查过更新。"
    }

    private func checkUpdates() {
        checkingUpdate = true
        Task {
            defer { checkingUpdate = false }
            do {
                if let rel = try await app.updater.check() {
                    app.updatePrompt = rel
                } else {
                    app.toastMessage = "已是最新版本"
                }
            } catch {
                app.showError(error)
            }
        }
    }
}

struct UpdatePromptSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let release: Release

    private var ipaFile: ReleaseFile? {
        release.file(suffix: "-ios-unsigned.ipa")
    }

    var body: some View {
        NavigationStack {
            List {
                Section("版本信息") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("D101 \(release.version)").font(.headline)
                        Text("当前版本 \(app.updater.version)").font(.caption).foregroundColor(.secondary)
                        Text(release.notes.isEmpty ? "这个版本没有写更新说明。" : release.notes)
                            .font(.subheadline)
                            .padding(.top, 4)
                    }
                    .padding(.vertical, 4)
                }

                Section("安装说明") {
                    if let file = ipaFile {
                        let mb = String(format: "%.1f", Double(file.size) / 1_048_576.0)
                        Text("未签名安装包约 \(mb) MB。下载后请使用自签工具（如 AltStore、SideStore、TrollStore）覆盖安装，角色卡与存档会保留。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Button {
                            if let url = URL(string: file.url) { openURL(url) }
                        } label: {
                            Label("直接下载 IPA", systemImage: "arrow.down.circle")
                        }
                    } else {
                        Text("这个版本没有附带 iOS 安装包，请前往下载页查看。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    Button {
                        if let url = URL(string: Updater.pageUrl) { openURL(url) }
                    } label: {
                        Label("打开下载页", systemImage: "safari")
                    }
                    Button("忽略这个版本", role: .destructive) {
                        app.updater.skip(release)
                        dismiss()
                    }
                }
            }
            .navigationTitle("发现新版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("以后再说") { dismiss() }
                }
            }
        }
    }
}

struct LlmProfileEditorView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let initial: LlmProfile?

    @State private var id = CocChars.newId()
    @State private var name = ""
    @State private var kind: ProviderKind = .openai
    @State private var baseUrl = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var maxTokens = 8000
    @State private var contextTokens = 64000
    @State private var toolMode: ToolMode = .native
    @State private var thinking: ThinkingMode = .auto
    @State private var effort: Effort = .auto
    @State private var priceIn = ""
    @State private var priceCache = ""
    @State private var priceOut = ""
    @State private var models: [String] = []
    @State private var testing = false
    @State private var fetching = false
    @State private var statusText = ""

    var body: some View {
        NavigationStack {
            Form {
                if initial == nil {
                    Section("常用服务商预设") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(Preset.all, id: \.label) { preset in
                                    Button(preset.label) {
                                        name = preset.label
                                        kind = preset.kind
                                        baseUrl = preset.baseUrl
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }

                Section("连接设置") {
                    TextField("显示名称", text: $name)
                    Picker("接口类型", selection: $kind) {
                        Text("OpenAI 兼容").tag(ProviderKind.openai)
                        Text("Anthropic").tag(ProviderKind.anthropic)
                        Text("Gemini").tag(ProviderKind.gemini)
                    }
                    TextField("接口地址（https://...）", text: $baseUrl)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(initial?.hasKey == true ? "留空保持原密钥" : "API 密钥（本机钥匙串加密）", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("模型名称", text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Button(fetching ? "获取中…" : "获取模型列表") { fetchModels() }
                            .disabled(fetching || baseUrl.isEmpty)
                        Spacer()
                        Button(testing ? "测试中…" : "测试连接") { testConnection() }
                            .disabled(testing || baseUrl.isEmpty || model.isEmpty)
                    }
                    if !models.isEmpty {
                        Picker("选择模型", selection: $model) {
                            ForEach(models, id: \.self) { m in Text(m).tag(m) }
                        }
                    }
                    if !statusText.isEmpty {
                        Text(statusText).font(.footnote).foregroundColor(.secondary)
                    }
                }

                Section("思考与工具") {
                    Picker("工具调用方式", selection: $toolMode) {
                        Text("原生工具调用").tag(ToolMode.native)
                        Text("文字指令（兼容旧模型）").tag(ToolMode.json)
                    }
                    Picker("思考开关", selection: $thinking) {
                        Text("跟随模型").tag(ThinkingMode.auto)
                        Text("开启").tag(ThinkingMode.on)
                        Text("关闭").tag(ThinkingMode.off)
                    }
                    if thinking == .on {
                        Picker("思考强度", selection: $effort) {
                            ForEach(Effort.allCases, id: \.self) { e in Text(e.label).tag(e) }
                        }
                    }
                    Stepper("上下文上限：\(contextTokens)", value: $contextTokens, in: 8000...256000, step: 4000)
                    Stepper("最大输出：\(maxTokens)", value: $maxTokens, in: 1000...32000, step: 1000)
                }

                Section("单价（每百万 token，选填）") {
                    TextField("输入单价", text: $priceIn).keyboardType(.decimalPad)
                    TextField("缓存命中单价", text: $priceCache).keyboardType(.decimalPad)
                    TextField("输出单价", text: $priceOut).keyboardType(.decimalPad)
                }
            }
            .navigationTitle(initial == nil ? "添加接口" : "编辑接口")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(baseUrl.trimmingCharacters(in: .whitespaces).isEmpty || model.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let p = initial {
                    id = p.id; name = p.name; kind = p.kind; baseUrl = p.baseUrl; model = p.model
                    maxTokens = p.maxTokens; contextTokens = p.contextTokens; toolMode = p.toolMode
                    thinking = p.thinking; effort = p.effort
                    priceIn = p.priceInput.map { String($0) } ?? ""
                    priceCache = p.priceCache.map { String($0) } ?? ""
                    priceOut = p.priceOutput.map { String($0) } ?? ""
                }
            }
        }
    }

    private func buildProfile() -> LlmProfile {
        let hasNewKey = !apiKey.trimmingCharacters(in: .whitespaces).isEmpty
        if hasNewKey {
            app.services.secrets.set("llm-\(id)", value: apiKey.trimmingCharacters(in: .whitespaces))
        }
        return LlmProfile(
            id: id,
            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? model : name.trimmingCharacters(in: .whitespaces),
            kind: kind,
            baseUrl: Dice.address(baseUrl),
            model: model.trimmingCharacters(in: .whitespaces),
            maxTokens: maxTokens,
            contextTokens: contextTokens,
            toolMode: toolMode,
            thinking: thinking,
            effort: effort,
            priceInput: Double(priceIn),
            priceCache: Double(priceCache),
            priceOutput: Double(priceOut),
            hasKey: hasNewKey || (initial?.hasKey == true)
        )
    }

    private func fetchModels() {
        fetching = true
        statusText = "正在获取模型列表…"
        let p = buildProfile()
        Task {
            defer { fetching = false }
            do {
                models = try await app.services.llm.listModels(p)
                if model.isEmpty, let first = models.first { model = first }
                statusText = "获取到 \(models.count) 个模型"
            } catch {
                statusText = error.localizedDescription
            }
        }
    }

    private func testConnection() {
        testing = true
        statusText = "正在测试连接…"
        let p = buildProfile()
        Task {
            defer { testing = false }
            do {
                let res = try await app.services.llm.test(p)
                statusText = res.tools ? "连接成功，且支持原生工具调用" : "连接成功，但模型未触发工具调用，建议将“工具调用方式”改为“文字指令”"
            } catch {
                statusText = error.localizedDescription
            }
        }
    }

    private func save() {
        do {
            try app.store.save(buildProfile())
            app.refresh()
            dismiss()
        } catch {
            app.showError(error)
        }
    }
}
