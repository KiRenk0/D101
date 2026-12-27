import SwiftUI
import PhotosUI
import D101Core

struct PlayPanelsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let table: GameTable
    let hostTable: HostTable?
    /// 局面每次变化都会递增，靠它刷新已经打开的页面
    let version: Int
    /// 收起这一页并跳到记录里的某一条
    var onJump: (Int) -> Void = { _ in }

    @State private var tab = 0
    @State private var memoryEdit: MemoryEdit?
    @State private var talkTo: TalkTarget?
    /// 写好的话，等弹出页收起后再说出口
    @State private var talkText: (target: TalkTarget, text: String)?
    @State private var showBackstage = false
    @State private var askSpoiler = false
    @State private var journeySheet: JourneySheet?
    @State private var bagSeat = ""
    @State private var bagSheet: BagSheet?
    @State private var deskSheet: DeskSheet?
    @State private var showWall = false
    @State private var showPublic = false
    @State private var noteText = ""
    @State private var summaryText = ""
    @State private var summaryRevealed = false
    @State private var shareFile: ShareFile?
    @State private var diceExpr = "1D100"
    @State private var newSeatName = ""
    @State private var patchTarget: Seat?
    @State private var editingWorldItem: WorldItem?
    @State private var showAddWorld = false
    @State private var editingSeat: Seat?
    @State private var showAddSeat = false
    @State private var showGameSettings = false

    private var state: GameState { table.view.state }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("角色").tag(0)
                    Text("背包").tag(4)
                    Text("桌面").tag(5)
                    Text("行程").tag(7)
                    Text("线索").tag(1)
                    Text("记事").tag(6)
                    Text("笔记").tag(2)
                    Text("管理").tag(3)
                }
                .pickerStyle(.segmented)
                .padding()

                List {
                    switch tab {
                    case 0: charactersTab
                    case 1: cluesTab
                    case 2: notesTab
                    case 4: bagTab
                    case 5:
                        Section {
                            Button { showPublic = true } label: { Label("公共桌面", systemImage: "tv") }
                        } footer: {
                            Text("占满屏幕，只显示公开内容。可以把设备摊在桌上，或者隔空播放给大家看。")
                        }
                        DeskTab(table: table, host: hostTable, version: version, sheet: $deskSheet)
                    case 6: MemoryTab(table: table, version: version, editing: $memoryEdit, jump: onJump)
                    case 7: JourneyTab(table: table, host: hostTable, version: version, sheet: $journeySheet)
                    default: manageTab
                    }
                }
            }
            .navigationTitle("本局详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
            .onAppear {
                noteText = table.notes
                summaryText = state.summary?.text ?? ""
            }
            .sheet(item: $shareFile) { f in ShareSheet(items: [f.url]) }
            .modifier(LedgerSheets(table: table, hostTable: hostTable, memoryEdit: $memoryEdit, showBackstage: $showBackstage, askSpoiler: $askSpoiler, journey: $journeySheet))
            .sheet(item: $talkTo, onDismiss: speak) { t in
                TalkForm(target: t) { text in talkText = (target: t, text: text) }
            }
            .sheet(item: $bagSheet) { s in
                if let seat = currentBagSeat, let src = bagSource(seat) {
                    BagSheetView(source: src, sheet: s).environmentObject(app)
                }
            }
            .sheet(item: $deskSheet) { s in
                if let host = hostTable { DeskSheetView(host: host, sheet: s).environmentObject(app) }
            }
            .fullScreenCover(isPresented: $showWall) {
                WallScreen(table: table, version: version).environmentObject(app)
            }
            .fullScreenCover(isPresented: $showPublic) {
                PublicTableView(table: table, host: hostTable, version: version).environmentObject(app)
            }
            .sheet(item: $patchTarget) { seat in
                if let host = hostTable, let st = state.status[seat.id], let ch = seat.character {
                    ManualPatchSheet(host: host, seat: seat, character: ch, current: st)
                        .environmentObject(app)
                }
            }
            .sheet(item: $editingWorldItem) { item in
                WorldNoteEditorSheet(table: table, initial: item)
            }
            .sheet(isPresented: $showAddWorld) {
                WorldNoteEditorSheet(table: table, initial: nil)
            }
            .sheet(item: $editingSeat) { seat in
                if let host = hostTable {
                    SeatEditorSheet(host: host, initial: seat)
                        .environmentObject(app)
                }
            }
            .sheet(isPresented: $showAddSeat) {
                if let host = hostTable {
                    SeatEditorSheet(host: host, initial: nil)
                        .environmentObject(app)
                }
            }
            .sheet(isPresented: $showGameSettings) {
                if let host = hostTable {
                    GameSettingsSheet(host: host)
                        .environmentObject(app)
                }
            }
        }
    }

    /// 回答在对话里慢慢出来，所以连同这一页一起收起。
    private func speak() {
        guard let said = talkText else { return }
        talkText = nil
        let table = self.table
        dismiss()
        Task { @MainActor in
            do { try await table.talk(seatId: said.target.me.id, mateId: said.target.mate.id, text: said.text) }
            catch { app.showError(error) }
        }
    }

    /// 本机谁可以找这名 AI 同伴聊天；现在不行时为空。
    private func talker(_ mate: Seat) -> Seat? {
        guard mate.control == .ai, state.combat == nil, !state.events.isEmpty else { return nil }
        return state.investigators.first { table.mine.contains($0.id) && state.together($0.id, mate.id) }
    }

    /// 房主能不能单独请这位 AI 队友行动。
    private func canCall(_ mate: Seat) -> Bool {
        guard let host = hostTable, mate.control == .ai else { return false }
        if table.isKp { return true }
        // AI 主持的战斗里按顺序行动，不能插队；镜头不在这边的也先等一等
        return state.combat == nil && !state.events.isEmpty && host.mates.contains { $0.id == mate.id }
    }

    private func call(_ mate: Seat) {
        guard let host = hostTable else { return }
        dismiss()
        Task { @MainActor in
            do { try await host.mateTurn(seatId: mate.id) } catch { app.showError(error) }
        }
    }

    @ViewBuilder
    private var charactersTab: some View {
        ForEach(state.investigators, id: \.id) { seat in
            if let ch = seat.character, let st = state.status[seat.id] {
                Section(seat.displayName) {
                    HStack {
                        Text("HP \(st.hp)/\(ch.derived.hpMax)")
                        Spacer()
                        if ch.system == .coc7 {
                            Text("SAN \(st.san)  MP \(st.mp)/\(ch.derived.mpMax)  幸运 \(st.luck)")
                        } else if let r = ch.rpg {
                            Text("护甲 \(r.armor)  Lv.\(r.level)")
                        }
                    }
                    .font(.subheadline)
                    if !st.conditions.isEmpty {
                        Text("状态：" + st.conditions.map { Status.formatCondition($0, rounds: st.conditionRounds) }.joined(separator: "、"))
                            .font(.caption).foregroundColor(.orange)
                    }
                    if let me = talker(seat) {
                        Button { talkTo = TalkTarget(me: me, mate: seat) } label: {
                            Label("聊聊", systemImage: "bubble.left.and.bubble.right").font(.caption)
                        }
                        .disabled(table.busy)
                        .accessibilityLabel("找\(seat.displayName)聊聊")
                    }
                    if canCall(seat) {
                        Button { call(seat) } label: { Label("让他们行动", systemImage: "figure.walk").font(.caption) }
                            .disabled(table.busy)
                            .accessibilityLabel("让\(seat.displayName)行动")
                    }
                    if hostTable != nil || table.mine.contains(seat.id) {
                        Button {
                            bagSeat = seat.id
                            tab = 4
                        } label: {
                            Label("背包（\(st.items.count) 种\(Backpack.load(ch, st.held).over ? "，已超重" : "")）", systemImage: "bag").font(.caption)
                        }
                    }
                    if hostTable != nil && table.isKp {
                        Button {
                            patchTarget = seat
                        } label: {
                            Label("修正数值", systemImage: "slider.horizontal.3")
                                .font(.caption)
                        }
                    }
                    if table.mine.contains(seat.id) {
                        let skills: [(String, Int)] = ch.system == .coc7
                            ? ch.skills.sorted(by: { $0.value > $1.value })
                            : (ch.rpg?.skills.sorted(by: { $0.value > $1.value }) ?? [])
                        ForEach(skills.prefix(12), id: \.0) { sk, val in
                            HStack {
                                Button(sk) {
                                    Task {
                                        do { try await table.check(seatId: seat.id, skill: sk, extra: table.defaultCheck) }
                                        catch { app.showError(error) }
                                    }
                                    dismiss()
                                }
                                Spacer()
                                Text("\(val)").foregroundColor(.secondary)
                                let pinned = table.pinnedSkills(characterId: ch.id).contains(sk)
                                Button {
                                    table.togglePin(characterId: ch.id, skill: sk)
                                } label: {
                                    Image(systemName: pinned ? "pin.fill" : "pin")
                                        .font(.caption)
                                        .foregroundColor(pinned ? .accentColor : .secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        Section("自由掷骰") {
            HStack {
                TextField("例如 1D100 或 2D6+3", text: $diceExpr)
                Button("掷骰") {
                    Task {
                        do { try await table.roll(expr: diceExpr) }
                        catch { app.showError(error) }
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var bagSeats: [Seat] {
        let all = state.investigators.filter { hostTable != nil || table.mine.contains($0.id) }
        return all.filter { table.mine.contains($0.id) } + all.filter { !table.mine.contains($0.id) }
    }

    private var currentBagSeat: Seat? { bagSeats.first(where: { $0.id == bagSeat }) ?? bagSeats.first }

    private func bagSource(_ seat: Seat) -> BagSource? {
        guard let ch = seat.character, let st = state.status[seat.id] else { return nil }
        let table = self.table
        return BagSource(
            card: ch, status: st, items: st.held, stash: state.stash,
            mates: state.investigators.filter { $0.id != seat.id },
            canAct: hostTable != nil || table.mine.contains(seat.id), canEdit: hostTable != nil
        ) { m in
            try await table.item(seatId: seat.id, m)
        }
    }

    @ViewBuilder
    private var bagTab: some View {
        if let seat = currentBagSeat, let src = bagSource(seat) {
            if bagSeats.count > 1 {
                Picker("谁的背包", selection: Binding(get: { seat.id }, set: { bagSeat = $0 })) {
                    ForEach(bagSeats) { s in Text(s.displayName).tag(s.id) }
                }
            }
            BagSections(source: src) { bagSheet = $0 }
        } else {
            Text("没有可以查看的背包。").font(.subheadline).foregroundColor(.secondary)
            if !state.stash.isEmpty { Text("全队公共物品：\(Backpack.names(state.stash))").font(.subheadline) }
        }
    }

    @ViewBuilder
    private var cluesTab: some View {
        Section {
            Button { showWall = true } label: { Label("打开线索墙（\(state.pins.count) 张）", systemImage: "point.3.connected.trianglepath.dotted") }
        } footer: {
            Text("把线索、人物和便签钉在一起，连上线，写下你们的推理。")
        }
        if let cb = state.combat {
            Section("战斗顺序（第 \(cb.round) 轮）") {
                ForEach(Array(cb.order.enumerated()), id: \.element.id) { i, c in
                    HStack {
                        Text(i == cb.turn ? "▶ \(c.name)" : c.name)
                            .fontWeight(i == cb.turn ? .bold : .regular)
                        Spacer()
                        if table.isKp, let hp = c.hp, let hpMax = c.hpMax {
                            Text("HP \(hp)/\(hpMax)").font(.caption).foregroundColor(.secondary)
                        } else if let inj = c.injury {
                            Text(inj).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        Section("已发现线索（\(state.clueList.count)）") {
            if state.clueList.isEmpty {
                Text("还没有线索。").font(.subheadline).foregroundColor(.secondary)
            } else {
                ForEach(state.clues) { ev in clueRow(ev) }
            }
        }
        // 共用屏幕时只列大家都知道的
        let world = WorldDirectory.build(visibleState: table.shared ? table.publicView().state : state, notes: table.worldNotes)
        Section {
            if world.isEmpty {
                Text("暂无记录。").font(.subheadline).foregroundColor(.secondary)
            } else {
                ForEach(world) { item in
                    Button {
                        editingWorldItem = item
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(item.name).font(.subheadline.weight(.semibold)).foregroundColor(.primary)
                                Spacer()
                                Text(item.kind == "npc" ? "人物" : "地点").font(.caption2).foregroundColor(.secondary)
                            }
                            if !item.summary.isEmpty { Text(item.summary).font(.caption).foregroundColor(.secondary) }
                            if !item.note.isEmpty { Text("备注：\(item.note)").font(.caption).foregroundColor(.accentColor) }
                        }
                    }
                }
            }
            Button {
                showAddWorld = true
            } label: {
                Label("新增人物或地点备注", systemImage: "plus")
            }
        } header: {
            Text("人物与地点")
        }
    }

    /// 共用屏幕时，私人线索连标题也不显示。
    @ViewBuilder
    private func clueRow(_ ev: GameEvent) -> some View {
        if table.shared && ev.vis != .public {
            Text("有一条私人线索，请在对话中由本人查看。").font(.subheadline).foregroundColor(.secondary)
        } else if case .clue(let cl) = ev.kind {
            VStack(alignment: .leading, spacing: 3) {
                Text(cl.title).font(.headline)
                Text(cl.text).font(.subheadline)
                if table.isKp && ev.vis != .public { Text("并非所有人可见").font(.caption).foregroundColor(.secondary) }
            }
        }
    }

    @ViewBuilder
    private var notesTab: some View {
        Section("私人笔记（仅存本机，不发给 AI 或队友）") {
            TextEditor(text: $noteText)
                .frame(minHeight: 160)
                .onChange(of: noteText) { val in
                    table.notes = val
                }
        }
        if let host = hostTable {
            Section("前情摘要（KP 记忆）") {
                if !table.isKp && !summaryRevealed {
                    Button("查看摘要（可能含剧透）") { summaryRevealed = true }
                } else {
                    TextEditor(text: $summaryText)
                        .frame(minHeight: 120)
                    Button("保存摘要修改") {
                        Task {
                            do {
                                try await host.session.setSummary(summaryText)
                                app.toastMessage = "摘要已保存"
                            } catch {
                                app.showError(error)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var manageTab: some View {
        if let host = hostTable {
            Section("用量统计") {
                let u = host.usage
                let tot = u.totalTokens
                LabeledContent("输入 / 输出", value: "\(tot.input) / \(tot.output)")
                if tot.cacheRead > 0 {
                    LabeledContent("缓存命中", value: "\(tot.cacheRead)")
                }
                LabeledContent("估算费用", value: GameUsage.formatCosts(u.totalCosts))
                if !u.turns.isEmpty {
                    Button("清空统计", role: .destructive) { host.clearUsage() }
                }
            }

            Section("本局设置与主持") {
                Button {
                    showGameSettings = true
                } label: {
                    Label("修改本局设置（模组/资料/模型/要求）", systemImage: "gearshape")
                }
                Button {
                    if table.isKp { showBackstage = true } else { askSpoiler = true }
                } label: {
                    Label("幕后", systemImage: "eye.slash")
                }
                if let kp = state.seat(Seat.kp) {
                    Picker("主持人 (KP)", selection: Binding(
                        get: { kp.control },
                        set: { ctrl in
                            Task {
                                do { try await host.setKpControl(ctrl) }
                                catch { app.showError(error) }
                            }
                        }
                    )) {
                        Text("AI 主持").tag(Control.ai)
                        Text("真人主持").tag(Control.local)
                    }
                }
            }

            Section("座位管理") {
                ForEach(state.investigators, id: \.id) { s in
                    Button {
                        editingSeat = s
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.displayName).foregroundColor(.primary)
                                if let ch = s.character {
                                    Text(ch.name).font(.caption).foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            Text(s.control == .ai ? "AI" : (s.control == .local ? "真人" : "联机"))
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task {
                                do { try await host.removeSeat(s.id) }
                                catch { app.showError(error) }
                            }
                        } label: {
                            Label("移除", systemImage: "trash")
                        }
                    }
                }
                Button {
                    showAddSeat = true
                } label: {
                    Label("添加角色或远程空位", systemImage: "person.badge.plus")
                }
                Button("整轮重来（连骰子重掷）", role: .destructive) {
                    Task {
                        do { try await host.regenerate(); dismiss() }
                        catch { app.showError(error) }
                    }
                }
                .disabled(host.busy)
            }

            Section("导出与分支") {
                Button("导出为 Markdown (.md)") { exportTranscript(html: false) }
                Button("导出为独立网页 (.html)") { exportTranscript(html: true) }
                Button("从当前进度创建存档分支") {
                    do {
                        let copy = try host.branch(upToSeq: state.lastSeq)
                        app.refresh()
                        app.toastMessage = "已创建分支：\(copy.title)"
                    } catch {
                        app.showError(error)
                    }
                }
            }
        } else {
            Section("导出") {
                Button("导出为 Markdown (.md)") { exportTranscript(html: false) }
                Button("导出为独立网页 (.html)") { exportTranscript(html: true) }
            }
        }
    }

    private func exportTranscript(html: Bool) {
        let content = html
            ? Transcript.toHtml(title: table.title, system: table.system, seats: state.seats, log: state.events, includePrivate: false)
            : Transcript.toMarkdown(title: table.title, system: table.system, seats: state.seats, log: state.events, includePrivate: false)
        let safe = table.title.replacingOccurrences(of: "/", with: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).\(html ? "html" : "md")")
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            shareFile = ShareFile(url: url)
        } catch {
            app.showError(error)
        }
    }
}

/// 记事、幕后和行程的弹出页，单独放一处，免得上面的界面太长。
private struct LedgerSheets: ViewModifier {
    let table: GameTable
    let hostTable: HostTable?
    @Binding var memoryEdit: MemoryEdit?
    @Binding var showBackstage: Bool
    @Binding var askSpoiler: Bool
    @Binding var journey: JourneySheet?

    func body(content: Content) -> some View {
        content
            .sheet(item: $memoryEdit) { e in MemoryForm(table: table, edit: e) }
            .sheet(item: $journey) { s in JourneySheetView(table: table, host: hostTable, sheet: s) }
            .sheet(isPresented: $showBackstage) {
                if let host = hostTable { BackstageView(host: host) }
            }
            .alert("可能包含剧透", isPresented: $askSpoiler) {
                Button("仍要查看") { showBackstage = true }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这里是主持人记下的后果和各方态度，可能剧透之后的发展。确定要查看吗？")
            }
    }
}

struct KpToolsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let table: HostTable

    @State private var assistantQuestion = ""
    @State private var clueTitle = ""
    @State private var clueText = ""
    @State private var sceneTitle = ""
    @State private var sceneDesc = ""
    @State private var handoutTitle = ""
    @State private var handoutCaption = ""
    @State private var handoutItem: PhotosPickerItem?
    @State private var handoutData: Data?
    @State private var handoutTarget = "public"
    @State private var showRuling = false
    @State private var rulingSent = false
    @State private var showAssist = false
    @State private var assistSent = false

    var body: some View {
        NavigationStack {
            Form {
                Section("AI 助理（仅 KP 可见）") {
                    TextField("查模组、问规则或构思台词…", text: $assistantQuestion)
                    Button("询问助理") {
                        let q = assistantQuestion
                        assistantQuestion = ""
                        Task {
                            do { try await table.ask(q); dismiss() }
                            catch { app.showError(error) }
                        }
                    }
                    .disabled(assistantQuestion.trimmingCharacters(in: .whitespaces).isEmpty || table.busy)
                }

                Section {
                    Button("裁定") { showRuling = true }
                        .disabled(table.session.state.investigators.allSatisfy { $0.control == .ai })
                } footer: {
                    Text("先把打算和代价说给玩家听，照做时才掷骰。")
                }

                Section {
                    Button("配合") { showAssist = true }
                        .disabled(table.session.state.investigators.count < 2)
                } footer: {
                    Text("有人帮忙、引开注意或掩护时，按规则给下一次检定加成。")
                }

                if table.session.state.combat != nil { combatSection }

                Section("切换场景") {
                    TextField("场景标题", text: $sceneTitle)
                    TextField("简短描述", text: $sceneDesc)
                    Button("更新场景") {
                        Task {
                            do {
                                try await table.session.act(name: "set_scene", args: ["title": .string(sceneTitle), "description": .string(sceneDesc)])
                                dismiss()
                            } catch { app.showError(error) }
                        }
                    }
                    .disabled(sceneTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Section("发放线索") {
                    TextField("线索标题", text: $clueTitle)
                    TextField("线索内容", text: $clueText, axis: .vertical).lineLimit(2...5)
                    Button("发放") {
                        Task {
                            do {
                                try await table.session.act(name: "give_clue", args: ["title": .string(clueTitle), "text": .string(clueText)])
                                dismiss()
                            } catch { app.showError(error) }
                        }
                    }
                    .disabled(clueTitle.trimmingCharacters(in: .whitespaces).isEmpty || clueText.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Section("发放图片手书") {
                    TextField("手书标题", text: $handoutTitle)
                    TextField("说明（可选）", text: $handoutCaption)
                    PhotosPicker(selection: $handoutItem, matching: .images) {
                        Label(handoutData == nil ? "从相册选择图片" : "已选图片（点击更换）", systemImage: "photo")
                    }
                    .onChange(of: handoutItem) { item in
                        guard let item else { return }
                        Task {
                            if let raw = try? await item.loadTransferable(type: Data.self) {
                                handoutData = compressHandoutImage(raw)
                            }
                        }
                    }
                    if let d = handoutData, let img = UIImage(data: d) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 160)
                            .cornerRadius(8)
                    }
                    Picker("可见对象", selection: $handoutTarget) {
                        Text("全体可见").tag("public")
                        Text("仅 KP").tag("kp")
                        ForEach(table.view.state.investigators, id: \.id) { s in
                            Text("仅 \(s.displayName)").tag(s.id)
                        }
                    }
                    Button("发放手书") {
                        guard let data = handoutData else { return }
                        let vis: D101Core.Visibility = handoutTarget == "public" ? .public : (handoutTarget == "kp" ? .kp : .seats([handoutTarget]))
                        Task {
                            do {
                                try await table.sendHandout(title: handoutTitle, caption: handoutCaption, imageData: data, mime: "image/jpeg", vis: vis)
                                app.toastMessage = "已发放手书"
                                dismiss()
                            } catch { app.showError(error) }
                        }
                    }
                    .disabled(handoutTitle.trimmingCharacters(in: .whitespaces).isEmpty || handoutData == nil)
                }
            }
            .navigationTitle("主持工具")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showRuling, onDismiss: {
                if rulingSent { dismiss() }
            }) {
                RulingForm(host: table) { rulingSent = true }
            }
            .sheet(isPresented: $showAssist, onDismiss: {
                if assistSent { dismiss() }
            }) {
                AssistForm(host: table) { assistSent = true }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private var combatSection: some View {
        Section {
            Menu("结束战斗") {
                ForEach(CombatEnd.all, id: \.id) { x in
                    Button(x.label) { endCombat(x.id) }
                }
            }
        } footer: {
            Text("撤离、谈成、躲过或制服对方，和打赢一样算解决了冲突。")
        }
    }

    private func endCombat(_ outcome: String) {
        Task {
            do {
                try await table.session.act(name: "combat", args: ["action": .string("end"), "outcome": .string(outcome)])
                dismiss()
            } catch { app.showError(error) }
        }
    }

    private func compressHandoutImage(_ data: Data) -> Data? {
        guard let img = UIImage(data: data) else { return data }
        let maxSide: CGFloat = 1280
        let size = img.size
        let scale = min(1.0, maxSide / max(size.width, size.height, 1))
        let target = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in img.draw(in: CGRect(origin: .zero, size: target)) }
        for q in stride(from: 0.78, through: 0.3, by: -0.15) {
            if let jpeg = resized.jpegData(compressionQuality: q), jpeg.count <= 950_000 {
                return jpeg
            }
        }
        return resized.jpegData(compressionQuality: 0.25)
    }
}

struct SettleView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let table: GameTable
    let hostTable: HostTable?

    @State private var campLoading = false
    @State private var campDraft: CampaignDraft?
    @State private var campTitle = ""
    @State private var campFacts = ""
    @State private var campRels = ""
    @State private var campClues = ""
    @State private var campEnding = ""
    @State private var endingBusy = false
    /// 出错原因。这一页在弹出层里，全局提示会被挡住
    @State private var campError = ""

    var body: some View {
        NavigationStack {
            List {
                let state = table.view.state
                let key = table.settleKey
                ForEach(state.investigators, id: \.id) { seat in
                    if let start = seat.character, let st = state.status[seat.id] {
                        let latest = app.store.character(start.id)
                        let info = Sheet.settled(start, status: st, latest: latest, game: key)
                        Section(seat.displayName) {
                            Text(info.settled ? "本局已结算过" : "尚未结算").font(.subheadline).foregroundColor(.secondary)
                            if !info.pending.isEmpty {
                                Text("待成长技能：\(info.pending.joined(separator: "、"))").font(.caption)
                            }
                            ForEach(info.lines, id: \.skill) { line in
                                Text("\(line.skill)：掷出 \(line.roll)，\(line.before) → \(line.after)").font(.caption)
                            }
                            if info.changed {
                                Button("结算并写回角色卡") {
                                    do {
                                        let result = Sheet.settle(start, status: st, latest: latest, game: key)
                                        try app.store.save(result.character)
                                        app.refresh()
                                        app.toastMessage = "已结算写回：\(result.character.name)"
                                    } catch {
                                        app.showError(error)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }

                if let host = hostTable {
                    Section("战役延续") {
                        if campDraft == nil {
                            Button {
                                extractCampaign(host)
                            } label: {
                                HStack {
                                    if campLoading { ProgressView().padding(.trailing, 4) }
                                    Text(campLoading ? "正在提取已知事实…" : "提取本局战役档案（已知事实/关系/线索）")
                                }
                            }
                            .disabled(campLoading)
                        } else {
                            TextField("战役名称", text: $campTitle)
                            Text("已知事实（每行一条）").font(.caption).foregroundColor(.secondary)
                            TextEditor(text: $campFacts).frame(minHeight: 70)
                            Text("人物关系（每行一条）").font(.caption).foregroundColor(.secondary)
                            TextEditor(text: $campRels).frame(minHeight: 60)
                            Text("遗留线索（每行一条）").font(.caption).foregroundColor(.secondary)
                            TextEditor(text: $campClues).frame(minHeight: 60)
                            Text("结局回访：回头看几次重要的选择带来了什么。请核对后再保存，下一局的主持人和同伴都会知道").font(.caption).foregroundColor(.secondary)
                            TextEditor(text: $campEnding).frame(minHeight: 100).accessibilityLabel("结局回访")
                            Button(endingBusy ? "正在回顾…" : "AI 写结局回访") { writeEnding(host) }
                                .disabled(endingBusy)
                            if !host.session.state.memories.isEmpty {
                                Text("目标、传闻和共同回忆 \(host.session.state.memories.count) 条会一并保存，可以先在“记事”栏核对。上面几项所有同伴都知道；这些只有当时在场的人知道。")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                            Text("还没兑现的后果和各方态度也会带到下一局，可以在“幕后”里查看。").font(.caption).foregroundColor(.secondary)
                            if !campError.isEmpty { Text(campError).font(.caption).foregroundColor(.red) }
                            Button("保存至战役并关联本局") {
                                saveCampaign(host)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(campTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            .navigationTitle("结团结算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private func extractCampaign(_ host: HostTable) {
        campLoading = true
        let existing = host.game.campaignId.flatMap { app.store.campaign($0) }
        Task {
            defer { campLoading = false }
            do {
                let d = try await host.extractCampaignFacts(existing: existing)
                campTitle = existing?.title ?? "\(host.title) 战役"
                campFacts = d.facts.joined(separator: "\n")
                campRels = d.relations.joined(separator: "\n")
                campClues = d.openClues.joined(separator: "\n")
                campDraft = d
            } catch {
                app.showError(error)
            }
        }
    }

    private func writeEnding(_ host: HostTable) {
        endingBusy = true
        campError = ""
        Task {
            defer { endingBusy = false }
            do { campEnding = try await host.writeEnding() }
            catch { campError = (error as? CocError)?.message ?? (error as? LlmError)?.message ?? error.localizedDescription }
        }
    }

    private func saveCampaign(_ host: HostTable) {
        func splitLines(_ s: String) -> [String] {
            s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let existing = host.game.campaignId.flatMap { app.store.campaign($0) }
        let now = Store.nowMs()
        // 以原来的战役为底，没有列在这一页的内容不能丢
        var camp = existing ?? Campaign(id: CocChars.newId(), createdAt: now, system: host.system)
        camp.title = String(campTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        camp.facts = splitLines(campFacts)
        camp.relations = splitLines(campRels)
        camp.openClues = splitLines(campClues)
        for id in host.view.state.investigators.compactMap({ $0.character?.id }) where !camp.characterIds.contains(id) {
            camp.characterIds.append(id)
        }
        camp.updatedAt = now
        camp = Ledger.save(camp, host.session.state)
        let ending = campEnding.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ending.isEmpty {
            // 同一局再次保存时替换，不重复添加
            let story = host.session.state.story ?? ""
            camp.endings = (camp.endings ?? []).filter { $0.game != story } + [CampaignEnding(game: story, title: host.title, text: ending)]
        }
        do {
            try app.store.save(camp)
            var nextGame = host.game
            nextGame.campaignId = camp.id
            try host.updateGame(nextGame)
            app.refresh()
            app.toastMessage = "已保存战役：\(camp.title)"
            campDraft = nil
        } catch {
            app.showError(error)
        }
    }
}

struct ManualPatchSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let host: HostTable
    let seat: Seat
    let character: D101Core.Character
    let current: Status

    @State private var hp = 0
    @State private var san = 0
    @State private var mp = 0
    @State private var luck = 0
    @State private var condText = ""
    @State private var itemsText = ""
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("核心数值") {
                    Stepper("生命 (HP)：\(hp)", value: $hp, in: 0...max(999, character.derived.hpMax))
                    if character.system == .coc7 {
                        Stepper("理智 (SAN)：\(san)", value: $san, in: 0...99)
                        Stepper("魔法 (MP)：\(mp)", value: $mp, in: 0...99)
                        Stepper("幸运：\(luck)", value: $luck, in: 0...99)
                    }
                }
                Section("状态（逗号分隔）") {
                    TextField("例如：中毒，倒地", text: $condText)
                }
                Section("物品（逗号分隔）") {
                    TextField("例如：煤油灯，旧钥匙", text: $itemsText)
                }
                Section("修正说明") {
                    TextField("例如：补发掉落物品 / 纠正扣血", text: $note)
                }
            }
            .navigationTitle("修正 · \(seat.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        let seps = CharacterSet(charactersIn: ",，、;\n")
                        let conds = condText.components(separatedBy: seps).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        let items = itemsText.components(separatedBy: seps).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        let patch = StatusPatch(
                            hp: hp != current.hp ? hp : nil,
                            mp: (character.system == .coc7 && mp != current.mp) ? mp : nil,
                            san: (character.system == .coc7 && san != current.san) ? san : nil,
                            luck: (character.system == .coc7 && luck != current.luck) ? luck : nil,
                            conditions: conds != current.conditions ? conds : nil,
                            items: items != current.items ? items : nil
                        )
                        Task {
                            do {
                                try await host.manualPatch(seatId: seat.id, patch: patch, note: note)
                                app.toastMessage = "已修正 \(seat.displayName) 的数值"
                                dismiss()
                            } catch { app.showError(error) }
                        }
                    }
                }
            }
            .onAppear {
                hp = current.hp; san = current.san; mp = current.mp; luck = current.luck
                condText = current.conditions.joined(separator: "，")
                itemsText = current.items.joined(separator: "，")
            }
        }
    }
}

struct WorldNoteEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let table: GameTable
    let initial: WorldItem?

    @State private var name = ""
    @State private var kind = "npc"
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                if initial == nil {
                    Picker("类型", selection: $kind) {
                        Text("人物").tag("npc")
                        Text("地点").tag("place")
                    }
                    .pickerStyle(.segmented)
                    TextField("名称", text: $name)
                } else {
                    LabeledContent("名称", value: initial!.name)
                    LabeledContent("类型", value: initial!.kind == "npc" ? "人物" : "地点")
                }
                Section("我的备注") {
                    TextEditor(text: $note).frame(minHeight: 120)
                }
            }
            .navigationTitle(initial == nil ? "新增备注" : "编辑备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let key = (initial?.name ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !key.isEmpty else { return }
                        var wn = table.worldNotes
                        if (initial?.kind ?? kind) == "npc" {
                            if trimmed.isEmpty { wn.npcs.removeValue(forKey: key) } else { wn.npcs[key] = trimmed }
                        } else {
                            if trimmed.isEmpty { wn.places.removeValue(forKey: key) } else { wn.places[key] = trimmed }
                        }
                        table.worldNotes = wn
                        dismiss()
                    }
                    .disabled(initial == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let i = initial {
                    name = i.name; kind = i.kind; note = i.note
                }
            }
        }
    }
}

struct SeatEditorSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let host: HostTable
    let initial: Seat?

    @State private var control: Control = .local
    @State private var name = ""
    @State private var characterId: String?

    private var cards: [D101Core.Character] {
        app.store.characters().filter { $0.system == host.system }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("操作方", selection: $control) {
                    Text("真人（本机）").tag(Control.local)
                    Text("AI 队友").tag(Control.ai)
                    Text("局域网玩家").tag(Control.remote)
                }
                TextField("座位显示名（可留空）", text: $name)
                Picker("角色卡", selection: $characterId) {
                    if control == .remote {
                        Text("由加入的玩家自选").tag(String?.none)
                    }
                    ForEach(cards, id: \.id) { c in
                        Text(c.name).tag(Optional(c.id))
                    }
                }
            }
            .navigationTitle(initial == nil ? "添加座位" : "编辑座位")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let card = characterId.flatMap { id in cards.first(where: { $0.id == id }) } ?? (initial?.character?.id == characterId ? initial?.character : nil)
                        Task {
                            do {
                                if let old = initial {
                                    try await host.updateSeat(seatId: old.id, control: control, name: name, character: card)
                                } else {
                                    try await host.addSeat(control: control, name: name, character: card)
                                }
                                dismiss()
                            } catch { app.showError(error) }
                        }
                    }
                    .disabled(control != .remote && characterId == nil && initial?.character == nil)
                }
            }
            .onAppear {
                if let s = initial {
                    control = s.control; name = s.name; characterId = s.character?.id
                } else {
                    characterId = cards.first?.id
                }
            }
        }
    }
}

struct GameSettingsSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let host: HostTable

    @State private var title = ""
    @State private var moduleId: String?
    @State private var bookIds = Set<String>()
    @State private var campaignId: String?
    @State private var kpModel = ""
    @State private var fallbackModel = ""
    @State private var visionModel = ""
    @State private var house = ""
    @State private var lines = ""
    @State private var veils = ""
    @State private var pace = Pace()
    @State private var guestIdeas = Game.defaultGuestIdeas

    var body: some View {
        NavigationStack {
            Form {
                Section("基本") {
                    TextField("存档名称", text: $title)
                    let camps = app.store.campaigns().filter { $0.system == host.system }
                    if !camps.isEmpty {
                        Picker("归属战役", selection: $campaignId) {
                            Text("无").tag(String?.none)
                            ForEach(camps) { c in Text(c.title).tag(Optional(c.id)) }
                        }
                    }
                }
                Section("模组与资料") {
                    let mods = app.store.books().filter { $0.role == .module && ($0.system == nil || $0.system == host.system) }
                    Picker("模组", selection: $moduleId) {
                        Text("即兴创作").tag(String?.none)
                        ForEach(mods) { m in Text(m.title).tag(Optional(m.id)) }
                    }
                    let others = app.store.books().filter { $0.role != .module && ($0.system == nil || $0.system == host.system) }
                    ForEach(others) { b in
                        Toggle(b.title, isOn: Binding(
                            get: { bookIds.contains(b.id) },
                            set: { if $0 { bookIds.insert(b.id) } else { bookIds.remove(b.id) } }
                        ))
                    }
                }
                Section("本局模型（留空跟随全局设置）") {
                    let profiles = app.store.profiles()
                    Picker("KP 模型", selection: $kpModel) {
                        Text("跟随默认").tag("")
                        ForEach(profiles) { p in Text(p.name).tag(p.id) }
                    }
                    Picker("读图模型", selection: $visionModel) {
                        Text("与 KP 相同").tag("")
                        ForEach(profiles) { p in Text(p.name).tag(p.id) }
                    }
                    Picker("备用模型", selection: $fallbackModel) {
                        Text("跟随默认").tag("")
                        ForEach(profiles) { p in Text(p.name).tag(p.id) }
                    }
                }
                Section("给 AI 的额外要求") {
                    TextEditor(text: $house).frame(minHeight: 80)
                }
                PaceSection(pace: $pace)
                Section {
                    Stepper("每名加入者可用几次行动灵感：\(guestIdeas)", value: $guestIdeas, in: 0...999)
                } footer: {
                    Text("用你的模型接口，每次开桌重新计算；0 为不开放")
                }
                SafetyLimitsSection(lines: $lines, veils: $veils)
            }
            .navigationTitle("本局设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var next = host.game
                        next.title = title
                        next.moduleId = moduleId
                        next.bookIds = Array(bookIds)
                        next.campaignId = campaignId
                        next.house = house
                        next.lines = lines
                        next.veils = veils
                        next.pace = pace
                        next.guestIdeas = guestIdeas
                        var models = next.models
                        if kpModel.isEmpty { models.removeValue(forKey: TurnRole.kp.rawValue) } else { models[TurnRole.kp.rawValue] = kpModel }
                        if visionModel.isEmpty { models.removeValue(forKey: TurnRole.vision.rawValue) } else { models[TurnRole.vision.rawValue] = visionModel }
                        if fallbackModel.isEmpty { models.removeValue(forKey: "fallback") } else { models["fallback"] = fallbackModel }
                        next.models = models
                        do {
                            try host.updateGame(next)
                            app.refresh()
                            app.toastMessage = "已保存本局设置（下一轮生效）"
                            dismiss()
                        } catch { app.showError(error) }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                let g = host.game
                title = g.title
                moduleId = g.moduleId
                bookIds = Set(g.bookIds)
                campaignId = g.campaignId
                kpModel = g.models[TurnRole.kp.rawValue] ?? ""
                fallbackModel = g.models["fallback"] ?? ""
                visionModel = g.models[TurnRole.vision.rawValue] ?? ""
                house = g.house
                lines = g.lines ?? ""
                veils = g.veils ?? ""
                pace = g.pace ?? Pace()
                guestIdeas = g.guestIdeas ?? Game.defaultGuestIdeas
            }
        }
    }
}
