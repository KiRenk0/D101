import SwiftUI
import UniformTypeIdentifiers
import D101Core

struct CharactersView: View {
    @EnvironmentObject private var app: AppState
    @State private var showCreate = false
    @State private var showAiCreate = false
    @State private var showImporter = false
    @State private var reviewImport: CardImport?
    @State private var systemFilter: RuleSystem?

    private var cards: [D101Core.Character] {
        _ = app.storeVersion
        let all = app.store.characters()
        guard let systemFilter else { return all }
        return all.filter { $0.system == systemFilter }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("筛选规则", selection: $systemFilter) {
                        Text("全部").tag(RuleSystem?.none)
                        ForEach(RuleSystem.allCases, id: \.self) { sys in
                            Text(RpgSystem.shortLabel(sys)).tag(Optional(sys))
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if cards.isEmpty {
                    Section {
                        Text("还没有角色卡。可以手动创建、交给 AI 车卡或导入文件。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Section("角色卡（\(cards.count)）") {
                        ForEach(cards, id: \.id) { ch in
                            NavigationLink(destination: CharacterDetailView(character: ch)) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(ch.name).font(.headline)
                                        Text([RpgSystem.shortLabel(ch.system), ch.occupation, ch.rpg.map { "Lv.\($0.level)" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("HP \(ch.hp)/\(ch.derived.hpMax)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    try? app.store.deleteCharacter(ch.id)
                                    app.refresh()
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("角色卡")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showCreate = true } label: { Label("手动创建", systemImage: "square.and.pencil") }
                        Button { showAiCreate = true } label: { Label("AI 车卡（全规则）", systemImage: "sparkles") }
                        Button { showImporter = true } label: { Label("导入文件", systemImage: "square.and.arrow.down") }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showCreate) {
                CharacterEditorView(initial: nil) { saved in
                    try? app.store.save(saved)
                    app.refresh()
                }
            }
            .sheet(isPresented: $showAiCreate) {
                AiChargenView()
                    .environmentObject(app)
            }
            .sheet(item: Binding(
                get: { reviewImport.map { IdentifiableCardImport(value: $0) } },
                set: { reviewImport = $0?.value; app.pendingCardImport = nil }
            )) { wrapper in
                CardImportReviewView(imp: wrapper.value)
                    .environmentObject(app)
            }
            .onAppear {
                if let p = app.pendingCardImport {
                    reviewImport = p
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .json, .plainText, .pdf, .png]) { result in
                if case .success(let url) = result {
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let imp = try app.importer.card(name: url.lastPathComponent, data: data)
                        if let direct = imp.direct {
                            try app.store.save(direct)
                            app.refresh()
                            app.toastMessage = "已导入：\(direct.name)"
                        } else {
                            reviewImport = imp
                        }
                    } catch {
                        app.showError(error)
                    }
                }
            }
        }
    }
}

private struct IdentifiableCardImport: Identifiable {
    let id = UUID()
    let value: CardImport
}

struct CharacterDetailView: View {
    @EnvironmentObject private var app: AppState
    @State var character: D101Core.Character
    @State private var showEdit = false
    @State private var shareFile: ShareFile?

    var body: some View {
        List {
            Section("基本信息") {
                LabeledContent("姓名", value: character.name)
                LabeledContent("规则", value: RpgSystem.label(character.system))
                if !character.occupation.isEmpty { LabeledContent("职业", value: character.occupation) }
                LabeledContent("生命", value: "\(character.hp) / \(character.derived.hpMax)")
                if character.system == .coc7 {
                    LabeledContent("理智", value: "\(character.san) / \(character.sanMax)")
                    LabeledContent("魔法", value: "\(character.mp) / \(character.derived.mpMax)")
                    LabeledContent("幸运", value: "\(character.luck)")
                } else if let r = character.rpg {
                    LabeledContent("等级", value: "\(r.level)")
                    LabeledContent("护甲", value: "\(r.armor)")
                }
            }

            if character.system == .coc7 {
                Section("属性") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        ForEach(Attr.allCases, id: \.self) { a in
                            VStack {
                                Text(Rules.name(a)).font(.caption).foregroundColor(.secondary)
                                Text("\(character.attrs[a])").font(.headline)
                            }
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity)
                            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                if !character.skills.isEmpty {
                    Section("技能") {
                        ForEach(character.skills.sorted(by: { $0.value > $1.value }), id: \.key) { k, v in
                            LabeledContent(k, value: "\(v)")
                        }
                    }
                }
            } else if let r = character.rpg {
                Section("属性") {
                    ForEach(r.stats.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                        LabeledContent(k, value: "\(v)")
                    }
                }
                if !r.skills.isEmpty {
                    Section("技能") {
                        ForEach(r.skills.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                            LabeledContent(k, value: "\(v)")
                        }
                    }
                }
            }

            Section("背包") {
                NavigationLink {
                    CardBagView(card: character) { character = $0 }
                } label: {
                    Text(character.items.isEmpty ? "没有物品" : character.items.joined(separator: "、")).lineLimit(2)
                }
            }

            if !character.backstory.isEmpty {
                Section("背景") {
                    Text(character.backstory).font(.subheadline)
                }
            }

            if let persona = character.persona, !persona.isEmpty {
                Section("立场") {
                    Text(persona.describe()).font(.subheadline)
                }
            }

            Section("操作") {
                if character.system == .dnd5e {
                    Button {
                        do {
                            let (next, note) = try RpgChargen.levelUp(character)
                            try app.store.save(next)
                            character = next
                            app.refresh()
                            app.toastMessage = note
                        } catch {
                            app.showError(error)
                        }
                    } label: {
                        Label("升一级", systemImage: "arrow.up.circle")
                    }
                }
                if character.system == .coc7 {
                    Button {
                        if let st = try? CardPack.toSt(character) {
                            UIPasteboard.general.string = st
                            app.toastMessage = "已复制 .st 文字"
                        }
                    } label: {
                        Label("复制为 .st 文字", systemImage: "doc.on.clipboard")
                    }
                }
                Button {
                    do {
                        let data = try CardPack.write(character)
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(character.name).json")
                        try data.write(to: url)
                        shareFile = ShareFile(url: url)
                    } catch {
                        app.showError(error)
                    }
                } label: {
                    Label("导出角色卡 JSON", systemImage: "square.and.arrow.up")
                }
            }
        }
        .navigationTitle(character.name)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("编辑") { showEdit = true }
            }
        }
        .sheet(isPresented: $showEdit) {
            CharacterEditorView(initial: character) { saved in
                try? app.store.save(saved)
                character = saved
                app.refresh()
            }
        }
        .sheet(item: $shareFile) { f in
            ShareSheet(items: [f.url])
        }
    }
}

struct CharacterEditorView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let initial: D101Core.Character?
    let onSave: (D101Core.Character) -> Void

    @State private var system: RuleSystem = .coc7
    @State private var name = ""
    @State private var occupation = ""
    @State private var age = 25
    @State private var attrs = Attrs()
    @State private var luck = 50
    @State private var backstory = ""
    @State private var persona = Persona()
    @State private var skillsText = ""
    @State private var rpgJob = ""
    @State private var rpgOrigin = ""
    @State private var rpgLevel = 1
    @State private var ruleBookId: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    if initial == nil {
                        Picker("规则", selection: $system) {
                            ForEach(RuleSystem.allCases, id: \.self) { sys in
                                Text(RpgSystem.shortLabel(sys)).tag(sys)
                            }
                        }
                        .onChange(of: system) { sys in
                            if sys == .dnd5e || sys == .cpred {
                                let def = RpgSystem.of(sys)
                                rpgJob = def.classes.first?.name ?? ""
                                rpgOrigin = def.origins.first?.name ?? ""
                                rpgLevel = sys == .cpred ? 4 : 1
                            }
                        }
                    }
                    TextField("姓名", text: $name)
                    if system == .coc7 || system == .custom {
                        TextField("职业 / 定位", text: $occupation)
                    }
                    Stepper("年龄：\(age)", value: $age, in: 15...89)
                }

                if system == .coc7 {
                    Section {
                        Button("随机掷属性与幸运") {
                            attrs = Chargen.rollAttrs()
                            luck = (try? Chargen.rollLuck(age: age)) ?? 50
                        }
                        ForEach(Attr.allCases, id: \.self) { a in
                            Stepper("\(Rules.name(a))：\(attrs[a])", value: Binding(
                                get: { attrs[a] },
                                set: { attrs[a] = $0 }
                            ), in: 1...99)
                        }
                        Stepper("幸运：\(luck)", value: $luck, in: 1...99)
                    } header: {
                        Text("属性")
                    }
                    Section("技能（如：侦查 65，图书馆使用 70）") {
                        TextEditor(text: $skillsText).frame(minHeight: 70)
                    }
                } else if (system == .dnd5e || system == .cpred) && initial == nil {
                    let def = RpgSystem.of(system)
                    Section("快速建卡（保存时按规则自动计算属性、武器、护甲与资源）") {
                        Picker(def.className, selection: $rpgJob) {
                            ForEach(def.classes, id: \.name) { c in Text(c.name).tag(c.name) }
                        }
                        Picker(def.originName, selection: $rpgOrigin) {
                            ForEach(def.origins, id: \.name) { o in Text(o.name).tag(o.name) }
                        }
                        Stepper("\(def.levelName)：\(rpgLevel)", value: $rpgLevel, in: 1...(system == .dnd5e ? 20 : 10))
                    }
                } else if system == .custom && initial == nil {
                    let ruleBooks = app.store.books().filter { $0.role == .rules && $0.sheet != nil }
                    if !ruleBooks.isEmpty {
                        Section("按规则书模板创建（可选）") {
                            Picker("规则书", selection: $ruleBookId) {
                                Text("空白模板").tag(String?.none)
                                ForEach(ruleBooks) { b in Text(b.title).tag(Optional(b.id)) }
                            }
                        }
                    }
                }

                Section("背景") {
                    TextEditor(text: $backstory).frame(minHeight: 90)
                }

                Section {
                    TextField("在意的事，例如：失踪的妹妹", text: $persona.cares, axis: .vertical).lineLimit(1...4)
                    TextField("底线，例如：不伤害病人", text: $persona.line, axis: .vertical).lineLimit(1...4)
                    TextField("说话习惯，例如：紧张时会讲冷笑话", text: $persona.voice, axis: .vertical).lineLimit(1...4)
                    TextField("心事，例如：想找回父亲的怀表", text: $persona.want, axis: .vertical).lineLimit(1...4)
                } header: {
                    Text("立场")
                } footer: {
                    Text("可以不填，主要给 AI 扮演的同伴用。只有本人和 KP 看得到。每项最多 \(Persona.max) 字。")
                }
            }
            .navigationTitle(initial == nil ? "新建角色卡" : "编辑角色卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let c = initial {
                    system = c.system; name = c.name; occupation = c.occupation; age = c.age
                    attrs = c.attrs; luck = c.luck; backstory = c.backstory
                    persona = c.persona ?? Persona()
                    skillsText = RuleSheet.mapText(c.skills)
                } else {
                    attrs = Chargen.rollAttrs()
                    luck = (try? Chargen.rollLuck(age: age)) ?? 50
                }
            }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        func cut(_ s: String) -> String { String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Persona.max)) }
        let traits = Persona(cares: cut(persona.cares), line: cut(persona.line), voice: cut(persona.voice), want: cut(persona.want))
        let stance = traits.isEmpty ? nil : traits
        if (system == .dnd5e || system == .cpred) && initial == nil {
            do {
                var spec = try RpgChargen.suggest(system, job: rpgJob, origin: rpgOrigin, level: rpgLevel)
                spec.name = trimmed
                var ch = RpgChargen.build(spec)
                ch.age = age
                ch.backstory = backstory
                ch.persona = stance
                onSave(ch)
                dismiss()
            } catch {
                var ch = RpgChargen.blank(system, name: trimmed)
                ch.occupation = rpgJob; ch.age = age; ch.backstory = backstory; ch.persona = stance
                onSave(ch)
                dismiss()
            }
            return
        }
        if system == .custom && initial == nil {
            let sheet = ruleBookId.flatMap { app.store.book($0)?.sheet }
            var ch = sheet?.newCard(trimmed) ?? RpgChargen.blank(.custom, name: trimmed)
            ch.occupation = occupation; ch.age = age; ch.backstory = backstory; ch.persona = stance
            onSave(ch)
            dismiss()
            return
        }
        var ch = initial ?? D101Core.Character.create(name: trimmed, attrs: attrs, age: age)
        ch.name = trimmed
        ch.occupation = occupation
        ch.age = age
        ch.backstory = backstory
        ch.persona = stance
        if system == .coc7 {
            ch.attrs = attrs
            ch.luck = luck
            let parsed = RuleSheet.parseMap(skillsText)
            var clean: [String: Int] = [:]
            for (k, v) in parsed { clean[Skills.normalize(k)] = max(0, min(99, v)) }
            ch.skills = clean
            if initial == nil {
                let d = Rules.derive(attrs, age: age)
                ch.hp = d.hpMax; ch.mp = d.mpMax; ch.san = min(d.sanStart, ch.sanMax)
            }
        }
        onSave(ch)
        dismiss()
    }
}

struct AiChargenView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var system: RuleSystem = .coc7
    @State private var concept = ""
    @State private var occName = GameData.rules.occupations.first?.name ?? ""
    @State private var age = 25
    @State private var level = 1
    @State private var ruleBookId: String?
    @State private var stepText = ""
    @State private var loading = false

    var body: some View {
        NavigationStack {
            Form {
                Section("规则与描述") {
                    Picker("规则", selection: $system) {
                        ForEach(RuleSystem.allCases, id: \.self) { sys in
                            Text(RpgSystem.shortLabel(sys)).tag(sys)
                        }
                    }
                    .onChange(of: system) { sys in
                        level = sys == .cpred ? 4 : 1
                    }
                    TextField("例如：1920s 上海报社记者 / 精明半精灵游侠", text: $concept, axis: .vertical)
                        .lineLimit(3...6)
                    if system == .coc7 {
                        Picker("职业", selection: $occName) {
                            ForEach(GameData.rules.occupations, id: \.name) { o in
                                Text(o.name).tag(o.name)
                            }
                        }
                        Stepper("年龄：\(age)", value: $age, in: 15...89)
                    } else if system == .dnd5e || system == .cpred {
                        Stepper("等级：\(level)", value: $level, in: 1...(system == .dnd5e ? 20 : 10))
                    } else {
                        let ruleBooks = app.store.books().filter { $0.role == .rules }
                        if !ruleBooks.isEmpty {
                            Picker("参考规则书", selection: $ruleBookId) {
                                Text("无").tag(String?.none)
                                ForEach(ruleBooks) { b in Text(b.title).tag(Optional(b.id)) }
                            }
                        }
                    }
                }
                Section {
                    Button {
                        generate()
                    } label: {
                        HStack {
                            Spacer()
                            if loading { ProgressView().padding(.trailing, 6) }
                            Text(loading ? (stepText.isEmpty ? "正在生成…" : "\(stepText)…") : "开始生成角色卡")
                            Spacer()
                        }
                    }
                    .disabled(loading || concept.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("AI 车卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func generate() {
        loading = true
        stepText = "构思中"
        Task {
            defer { loading = false; stepText = "" }
            do {
                let profile = try app.services.profileFor(.kp)
                let ask: AiLibrary.Ask = { sys, user in
                    let r = try await app.services.llm.chat(profile: profile, request: ChatRequest(system: sys, messages: [.user(user)]))
                    return r.text
                }
                if system == .coc7 {
                    let card = try await AiLibrary.generateCocCard(ask, concept: concept, occupationName: occName, age: age)
                    try app.store.save(card)
                    app.refresh()
                    app.toastMessage = "已生成角色卡：\(card.name)"
                } else {
                    let book = ruleBookId.flatMap { app.store.book($0) }
                    let opts = AiCardOptions(system: system, concept: concept, level: level, rules: book) { step in
                        Task { @MainActor in stepText = step }
                    }
                    let res = try await RpgLibrary.create(ask: ask, options: opts)
                    try app.store.save(res.character)
                    app.refresh()
                    app.toastMessage = "已生成角色卡：\(res.character.name)"
                }
                dismiss()
            } catch {
                app.showError(error)
            }
        }
    }
}

struct CardImportReviewView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let imp: CardImport

    @State private var system: RuleSystem = .coc7
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("识别结果") {
                    TextField("角色姓名", text: $name)
                    Picker("所属规则", selection: $system) {
                        ForEach(RuleSystem.allCases, id: \.self) { s in
                            Text(RpgSystem.shortLabel(s)).tag(s)
                        }
                    }
                }
                let warnings = Drafts.review(imp.draft)
                if !warnings.isEmpty {
                    Section("核对提示") {
                        ForEach(warnings, id: \.self) { w in
                            Text("• \(w)").font(.footnote).foregroundColor(.orange)
                        }
                    }
                }
                if !imp.draft.backstory.isEmpty {
                    Section("背景预览") {
                        Text(String(imp.draft.backstory.prefix(600))).font(.footnote)
                    }
                }
            }
            .navigationTitle("核对导入角色卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var ch: D101Core.Character
                        if system == .coc7 {
                            ch = Drafts.toCharacter(imp.draft)
                        } else {
                            ch = RpgText.from(system, file: imp).character
                        }
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { ch.name = trimmed }
                        do {
                            try app.store.save(ch)
                            app.refresh()
                            app.toastMessage = "已保存角色卡：\(ch.name)"
                            dismiss()
                        } catch {
                            app.showError(error)
                        }
                    }
                }
            }
            .onAppear {
                system = RpgText.guess(imp.text)
                name = imp.draft.name ?? "未命名角色"
            }
        }
    }
}
