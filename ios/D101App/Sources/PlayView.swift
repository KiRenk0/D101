import SwiftUI
import Combine
import D101Core

struct PlayHostContainerView: View {
    @ObservedObject var table: HostTable
    var body: some View {
        PlayScreen(table: table, hostTable: table, guestTable: nil)
    }
}

struct PlayGuestContainerView: View {
    @ObservedObject var table: GuestTable
    var body: some View {
        PlayScreen(table: table, hostTable: nil, guestTable: table)
    }
}

@MainActor
struct PlayScreen: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    let table: GameTable
    let hostTable: HostTable?
    let guestTable: GuestTable?

    @State private var input = ""
    @State private var selectedSeatId = ""
    @State private var channel: Channel = .action
    @State private var isSecret = false
    @State private var showPanels = false
    @State private var showSearch = false
    @State private var showSettle = false
    @State private var showKpTools = false
    @State private var showRoomHost = false
    @State private var showInvite = false
    @State private var helpFor: RulingBody?
    /// 选好的帮手，等弹出页收起后再回答，出错提示才看得见
    @State private var helperId: String?
    @State private var ruleDraft: HouseRuleDraft?
    /// 共用设备时现在是谁在看；空表示大家一起看
    @State private var reader = ""
    /// 本人点开过的私密内容
    @State private var opened = Set<String>()
    /// 只说给这些座位听
    @State private var whisper: [String] = []
    @State private var whisperCards: [String: String] = [:]
    @State private var showWhisper = false
    @State private var shareTarget: GameEvent?
    @State private var showMap = false
    @State private var showRecap = false
    @State private var recapText = ""
    @State private var recapLoading = false
    @State private var showScrollBottom = false
    @State private var zoomedHandout: HandoutBody?
    @State private var pickSeatForLobby: OpenSeat?
    @State private var searchQuery = ""
    @State private var highlightedSeq: Int?
    @State private var pushTargetId: String?
    @State private var pushHow = ""
    @State private var nowTick = Date()
    /// 朗读到哪里、哪些骰子滚过。只记账，变化时不用重画
    @State private var ear = LogReader()
    @StateObject private var dictation = Dictation()
    /// 口述写进输入框之后的样子；和现在的内容不同说明又动手改过
    @State private var spoken: String?
    @State private var askVoice = false
    @State private var voiceHelp: String?

    private var theme: D101Theme { D101Theme.palette(for: app.prefs.theme, scheme: scheme) }
    private var state: GameState { table.view.state }
    /// 平板上地图与对话并排，手机上单独占满一屏
    private var wide: Bool { sizeClass == .regular }
    private var currentSeat: Seat? {
        if let s = state.seat(selectedSeatId), table.mine.contains(s.id) { return s }
        if let first = table.mine.first { return state.seat(first) }
        return nil
    }

    private var visibleEvents: [GameEvent] {
        let known = Set(state.events.map(\.id))
        return state.events.filter { e in
            if case .seat = e.kind { return false }
            if case .status(let b) = e.kind, b.note.isEmpty { return false }
            if case .stash(let b) = e.kind, b.note.isEmpty { return false }
            if case .map(let b) = e.kind { return b.note != nil }
            if case .wall = e.kind { return false }
            if case .clock(let b) = e.kind, b.note.isEmpty { return false }
            if case .rulingNote(let b) = e.kind, b.fail.isEmpty { return false }
            // 旧事重新带进来时不逐条显示
            if case .memory(let b) = e.kind { return !b.removed && b.memory.eventId != nil && known.contains(b.memory.eventId ?? "") }
            if case .consequence = e.kind { return false }
            if case .standing(let b) = e.kind, b.note.isEmpty { return false }
            switch e.kind {
            case .place, .route: return false
            case .time, .travel, .downtime, .base: return !Transcript.plain(e, seats: state.seats).isEmpty
            default: break
            }
            if e.isSummary || e.isAssistant { return table.isKp }
            return true
        }
    }

    @ViewBuilder
    private var topBannerView: some View {
        if table.offline {
            HStack {
                Image(systemName: "wifi.slash")
                Text("与房主的连接已断开，正在重连…")
            }
            .font(.caption)
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(Color.orange.opacity(0.2))
        } else if let g = guestTable, g.guest.status != .playing {
            guestLobbyBar(g)
        }

        if state.paused { PausedBanner(table: table) }
        if let holder = table.holder { holderBanner(holder) }
        if let split = state.split { splitBanner(split) }
        if table.shared { readerBar }
        if let c = table.timer {
            HStack(spacing: 8) {
                Image(systemName: "timer").font(.caption)
                Text(c.title).font(.caption).foregroundColor(.secondary)
                CountdownText(countdown: c, font: .subheadline)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(theme.cardBg)
        }

        if let scene = sceneShown {
            HStack {
                Image(systemName: "mappin.and.ellipse").font(.caption)
                Text(scene.title).font(.caption.weight(.semibold))
                if let t = scene.time, !t.isEmpty {
                    Text("· \(t)").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if combatShown, let cb = state.combat, cb.order.indices.contains(cb.turn) {
                    Text("第\(cb.round)轮 · \(cb.order[cb.turn].name)")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.red)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(theme.cardBg)
            Divider()
        }
    }

    private var aiKp: Bool { state.seat(Seat.kp)?.control == .ai }

    /// 谁喊了“等等”。喊的人和 KP 可以收回。
    private func holderBanner(_ holder: String) -> some View {
        let mine = table.mine.contains(holder)
        let text: String
        if !mine {
            text = "\(state.seat(holder)?.displayName ?? "")喊了“等等”，先听听要说什么。"
        } else if !aiKp {
            text = "已经向 KP 示意，等你说完再继续。"
        } else if table.busy {
            text = "主持人正在停下，已经开始的掷骰会先做完。你可以先说。"
        } else {
            text = "主持人停下来了，请说。发出后会从这里接着讲。"
        }
        return HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill").foregroundColor(theme.accent)
            Text(text).font(.footnote)
            Spacer(minLength: 0)
            if mine || table.isKp {
                Button(mine ? "没事，继续" : "知道了") {
                    attempt { try await table.hold(seatId: mine ? holder : Seat.kp, on: false) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(theme.accent.opacity(0.15))
    }

    // MARK: - 分头行动和共用屏幕

    private func splitBanner(_ split: SplitBody) -> some View {
        let here = state.focusGroup
        let title = here?.title ?? ""
        let near = table.isKp || table.mine.contains { here?.seats.contains($0) == true }
        let groups = Party.describe(split) { state.seat($0)?.displayName ?? $0 }
        return VStack(alignment: .leading, spacing: 2) {
            Text("分头行动　\(groups)").font(.footnote)
            Text(near ? "镜头在\(title)。这里发生的事另一边看不到。" : "\(title)那边正在进行。你可以先写下打算，轮到你们时主持人会回应。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.accent.opacity(0.12))
    }

    private var readerBar: some View {
        HStack {
            Text("现在谁在看屏幕").font(.caption).foregroundColor(.secondary)
            Spacer()
            Picker("现在谁在看屏幕", selection: Binding(get: { nowReading }, set: { id in
                reader = id
                opened.removeAll()
            })) {
                Text("大家一起看").tag("")
                ForEach(table.mine, id: \.self) { id in Text(state.seat(id)?.displayName ?? id).tag(id) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .padding(.horizontal, 12)
        .background(theme.cardBg)
    }

    /// 座位变动后，原来选的人可能不在这台设备上了
    private var nowReading: String { table.mine.contains(reader) ? reader : "" }

    /// 共用屏幕时，几个人不在同一处就不显示场景，除非说明了是谁在看。
    private var sceneShown: D101Core.Scene? {
        guard table.shared else { return state.scene }
        if !nowReading.isEmpty { return state.seatScenes[nowReading] }
        let all = table.mine.map { state.seatScenes[$0] }
        guard let first = all.first, all.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private var combatShown: Bool {
        guard table.shared, let here = state.focusGroup else { return true }
        if !nowReading.isEmpty { return here.seats.contains(nowReading) }
        return table.mine.allSatisfy { here.seats.contains($0) }
    }

    /// 共用屏幕时，私密内容要由本人点开。每个本机角色都看得到的不用遮。
    private func covered(_ ev: GameEvent) -> Bool {
        guard table.shared, case .seats = ev.vis else { return false }
        if table.mine.allSatisfy({ ev.vis.canSee($0) }) { return false }
        return nowReading.isEmpty || !ev.vis.canSee(nowReading)
    }

    private func readers(_ ev: GameEvent) -> String {
        guard case .seats(let list) = ev.vis else { return "" }
        return list.map { state.seat($0)?.displayName ?? $0 }.joined(separator: "、")
    }

    /// 能把这条内容告诉大家的本机座位；公开的、只有 KP 知道的和场外发言不行。
    private func teller(_ ev: GameEvent) -> String? {
        guard !table.isSpectator, case .seats(let list) = ev.vis else { return nil }
        switch ev.kind {
        case .clue, .handout: break
        case .message(let m) where m.channel != .ooc: break
        default: return nil
        }
        if list.contains(nowReading) { return nowReading }
        return table.mine.first { $0 != Seat.kp && list.contains($0) }
    }

    /// 记录里的一条，连同谁能看到。
    private func entry(_ ev: GameEvent) -> some View {
        let cover = covered(ev)
        return VStack(alignment: .leading, spacing: 4) {
            if cover && !opened.contains(ev.id) {
                HStack {
                    Text("有一条只给 \(readers(ev)) 的内容").font(.footnote).foregroundColor(.secondary)
                    Spacer()
                    Button("我是本人，查看") { opened.insert(ev.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(8)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                if case .ruling(let b) = ev.kind { rulingRow(ev, b) } else { eventRow(ev) }
                if ev.vis != .public && !ev.isMap {
                    HStack {
                        Text(ev.vis == .kp ? "仅 KP 可见" : "仅 \(readers(ev)) 可见").font(.caption2).foregroundColor(theme.accent)
                        if cover {
                            Button("收起") { opened.remove(ev.id) }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 裁定

    private func rulingRow(_ ev: GameEvent, _ b: RulingBody) -> some View {
        let pending = state.rulings.contains { $0.body.rulingId == b.rulingId }
        var keep: (() -> Void)?
        if hostTable != nil {
            let check = b.check.isEmpty ? "不用掷骰" : b.check
            let risk = b.risk.isEmpty ? "" : "，代价是\(b.risk)"
            keep = { ruleDraft = HouseRuleDraft(text: "\(b.goal)：\(check)\(risk)") }
        }
        return RulingCard(
            ruling: b,
            name: state.seat(b.seatId)?.displayName ?? "",
            pending: pending,
            mine: table.mine.contains(b.seatId),
            busy: table.busy,
            canAskHelp: !helpers(b).isEmpty,
            highlighted: highlightedSeq == ev.seq,
            accent: theme.accent,
            onDo: { answer(b, .`do`) },
            onHelp: { helpFor = b },
            onDrop: { answer(b, .drop) },
            onKeep: keep
        )
    }

    private func helpers(_ b: RulingBody) -> [Seat] {
        state.investigators.filter { $0.id != b.seatId && state.together(b.seatId, $0.id) }
    }

    private func answer(_ b: RulingBody, _ choice: RulingChoice, helper: String? = nil) {
        attempt { try await table.answerRuling(seatId: b.seatId, rulingId: b.rulingId, choice: choice, helper: helper) }
    }

    private func attempt(_ run: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await run() } catch { app.showError(error) }
        }
    }

    private func hear() {
        let live = guestTable.map { $0.guest.status == .playing } ?? true
        ear.update(table, live: live, listening: dictation.listening, prefs: app.prefs, stopDictation: endVoice)
    }

    @ViewBuilder
    private func eventRow(_ ev: GameEvent) -> some View {
        let canEdit: Bool = {
            guard let host = hostTable, !host.busy else { return false }
            if case .message = ev.kind { return table.mine.contains(ev.by) }
            return false
        }()
        let branchFn: (() -> Void)? = hostTable.map { host in
            {
                do {
                    let copy = try host.branch(upToSeq: ev.seq)
                    app.refresh()
                    app.toastMessage = "已创建分支：\(copy.title)"
                } catch { app.showError(error) }
            }
        }
        let shareFn: (() -> Void)? = teller(ev).map { _ in
            { shareTarget = ev }
        }
        EventRowView(
            ev: ev,
            seats: state.seats,
            isKp: table.isKp,
            highlighted: highlightedSeq == ev.seq,
            canRetractEdit: canEdit,
            onPush: { checkId in
                pushTargetId = checkId
                pushHow = ""
            },
            onCopy: {
                UIPasteboard.general.string = Transcript.plain(ev, seats: state.seats)
                app.toastMessage = "已复制"
            },
            onRetractEdit: {
                guard let host = hostTable else { return }
                // 纸条和私密的话放回输入框时，仍然只给原来的人
                let heard = audience(of: ev.by)
                Task {
                    do {
                        if let old = try await host.retractLastMessage(by: ev.by) {
                            input = old
                            selectedSeatId = ev.by
                            isSecret = heard.secret
                            pickWhisper(heard.whisper)
                            saveUnsent()
                            app.toastMessage = "已撤回，原文已放回输入框"
                        }
                    } catch { app.showError(error) }
                }
            },
            onBranchHere: branchFn,
            onShare: shareFn,
            onOpenHandout: { ho in zoomedHandout = ho }
        )
        .modifier(DiceRoll(top: ear.spin(ev), calm: app.prefs.calm, done: { ear.shown(ev.id) }))
    }

    /// 某个座位最后一次发言是说给谁听的。
    private func audience(of seatId: String) -> (secret: Bool, whisper: [String]) {
        let found = state.events.last { e in
            if case .message = e.kind { return e.by == seatId }
            return false
        }
        guard let last = found, seatId != Seat.kp, case .seats(let list) = last.vis else { return (false, []) }
        // 分头行动时自动收窄的不算纸条
        if let group = state.groupOf(seatId), Set(group.seats) == Set(list) { return (false, []) }
        let others = list.filter { $0 != seatId }
        return (others.isEmpty, others)
    }

    private var timelineView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visibleEvents) { ev in
                        entry(ev).id(ev.seq)
                    }

                    if let draft = table.draft, !draft.text.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(draft.isPrivate ? "助理（仅 KP）" : "KP 正在输入…")
                                .font(.caption2)
                                .foregroundColor(theme.accent)
                            Text(draft.text).font(.body)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 10))
                        .id("draft")
                    }

                    if table.busy, let prog = table.progress {
                        HStack(spacing: 8) {
                            ProgressView().scaleEffect(0.8)
                            let elapsed = max(0, Int(nowTick.timeIntervalSince1970) - Int(prog.startedAt / 1000))
                            let stepText = prog.step > 0 ? "（第 \(prog.step) 步）" : ""
                            Text("\(prog.phase)\(stepText) · 已等待 \(elapsed)s")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 6)
                        .id("progress")
                    }

                    if let err = table.lastError, let host = hostTable {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("生成失败\(err.model.map { "（\($0)）" } ?? "")")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.red)
                            Text(err.message).font(.footnote)
                            HStack {
                                Button("重试") {
                                    Task {
                                        do { try await host.retry() }
                                        catch { app.showError(error) }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                Button("忽略") { host.dismissError() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(12)
            }
            .onChange(of: state.events.count) { _ in
                showScrollBottom = false
                if let last = state.events.last?.seq {
                    withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            .onChange(of: highlightedSeq) { seq in
                if let seq {
                    showScrollBottom = true
                    withAnimation { proxy.scrollTo(seq, anchor: .center) }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showScrollBottom || state.events.count > 20 {
                    Button {
                        showScrollBottom = false
                        if let last = state.events.last?.seq {
                            withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .padding(10)
                    }
                    .accessibilityLabel("回到底部")
                }
            }
        }
        .background(theme.paperBg)
    }

    private var mainColumn: some View {
        VStack(spacing: 0) {
            topBannerView
            timelineView
                .alert("告诉大家？", isPresented: Binding(get: { shareTarget != nil }, set: { if !$0 { shareTarget = nil } }), presenting: shareTarget) { ev in
                    Button("告诉大家") {
                        if let who = teller(ev) { attempt { try await table.share(seatId: who, eventId: ev.id) } }
                    }
                    Button("取消", role: .cancel) {}
                } message: { _ in
                    Text(state.split == nil ? "其他人会看到这条内容，说出去就收不回来了。" : "身边的人会看到这条内容，说出去就收不回来了。")
                }

            if let gate = table.gates.first {
                gateBanner(gate)
            }

            if !table.isSpectator {
                composerBar
            } else {
                HStack {
                    if guestTable?.guest.status == .playing { SafetyMenu(table: table) }
                    Text("旁观模式（只读，不占座位）")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    if app.prefs.read { quietButton.buttonStyle(.bordered).controlSize(.small) }
                }
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(theme.cardBg)
            }
        }
        .sheet(isPresented: $showWhisper) {
            WhisperSheet(others: others(currentSeat?.id ?? ""), now: whisper) { ids in
                pickWhisper(ids)
                isSecret = false
                saveUnsent()
            }
        }
        .sheet(isPresented: $showInvite) {
            InviteSheet(table: table, me: currentSeat?.id ?? "")
                .environmentObject(app)
        }
        .sheet(item: $helpFor) { b in
            HelperSheet(others: helpers(b)) { id in helperId = id }
                .onDisappear {
                    guard let id = helperId else { return }
                    helperId = nil
                    answer(b, .help, helper: id)
                }
        }
        .sheet(item: $ruleDraft) { d in
            if let host = hostTable { HouseRuleForm(host: host, old: nil, text: d.text) }
        }
    }

    private var playArea: some View {
            HStack(spacing: 0) {
                mainColumn
                if wide && showMap {
                    Divider()
                    MapPanelView(table: table, host: hostTable, version: table.version, pointed: table.pointed)
                        .frame(minWidth: 360)
                }
            }
            .navigationTitle(table.title.isEmpty ? "跑团" : table.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        saveUnsent()
                        app.closeTable()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if let host = hostTable {
                        Button {
                            showRoomHost = true
                        } label: {
                            Image(systemName: host.roomOpen ? "antenna.radiowaves.left.and.right.circle.fill" : "antenna.radiowaves.left.and.right")
                                .foregroundColor(!host.joins.isEmpty ? .red : (host.roomOpen ? .green : nil))
                        }
                        .accessibilityLabel("局域网开房")
                        Button {
                            openRecap(host, refresh: false)
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .accessibilityLabel("上次讲到")
                    }
                    Button { showMap.toggle() } label: { Image(systemName: state.board == nil ? "map" : "map.fill") }
                        .accessibilityLabel("地图")
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                    if table.isKp && hostTable != nil {
                        Button { showKpTools = true } label: { Image(systemName: "wand.and.stars") }
                    }
                    Button { showSettle = true } label: { Image(systemName: "flag") }
                    Button { showPanels = true } label: { Image(systemName: "sidebar.right") }
                }
            }
            .onAppear {
                if let u = table.unsent {
                    input = u.text
                    selectedSeatId = u.seat
                    isSecret = u.secret
                    if let m = u.mode { channel = m }
                    whisper = u.whisper ?? []
                    whisperCards = u.whisperCards ?? [:]
                } else {
                    selectedSeatId = table.mine.first ?? ""
                }
                updateIdleTimer()
                hear()
            }
            .onChange(of: table.version) { _ in hear() }
            .modifier(VoiceAlerts(ask: $askVoice, help: $voiceHelp, start: beginVoice))
            .onDisappear {
                dictation.cancel()
                UIApplication.shared.isIdleTimerDisabled = false
            }
            .onChange(of: table.busy) { _ in updateIdleTimer() }
            .onChange(of: hostTable?.roomRevision ?? 0) { _ in updateIdleTimer() }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { t in
                if table.busy { nowTick = t }
            }
            .onChange(of: table.noticeText) { text in
                if let text {
                    app.toastMessage = text
                    table.noticeText = nil
                }
            }
    }

    var body: some View {
        NavigationStack {
            playArea
            .sheet(isPresented: $showPanels) {
                PlayPanelsView(table: table, hostTable: hostTable, version: table.version, onJump: jump)
                    .environmentObject(app)
            }
            .sheet(isPresented: $showKpTools) {
                if let host = hostTable {
                    KpToolsView(table: host)
                        .environmentObject(app)
                }
            }
            .fullScreenCover(isPresented: Binding(get: { showMap && !wide }, set: { showMap = $0 })) {
                MapScreen(table: table, host: hostTable, version: table.version, pointed: table.pointed)
                    .environmentObject(app)
            }
            .sheet(isPresented: $showSettle) {
                SettleView(table: table, hostTable: hostTable)
                    .environmentObject(app)
            }
            .sheet(isPresented: $showRoomHost) {
                if let host = hostTable {
                    RoomHostSheet(table: host)
                        .environmentObject(app)
                }
            }
            .sheet(isPresented: $showRecap) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if recapLoading {
                                HStack { ProgressView(); Text("正在整理上次讲到…").foregroundColor(.secondary) }
                            } else {
                                Text(recapText.isEmpty ? "暂无可回顾内容。" : recapText)
                                    .font(.body)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .navigationTitle("上次讲到")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("关闭") { showRecap = false } }
                        if let host = hostTable {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("刷新") { openRecap(host, refresh: true) }
                                    .disabled(recapLoading)
                            }
                        }
                    }
                }
            }
            .sheet(item: Binding(
                get: { zoomedHandout.map { IdentifiableHandout(body: $0) } },
                set: { zoomedHandout = $0?.body }
            )) { item in
                NavigationStack {
                    ScrollView([.horizontal, .vertical]) {
                        VStack(spacing: 12) {
                            if let img = decodeDataUrlImage(item.body.image) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity)
                            }
                            if !item.body.caption.isEmpty {
                                Text(item.body.caption)
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal)
                            }
                        }
                        .padding()
                    }
                    .navigationTitle(item.body.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("关闭") { zoomedHandout = nil } }
                    }
                }
            }
            .sheet(item: $pickSeatForLobby) { seat in
                if let g = guestTable {
                    NavigationStack {
                        List {
                            let cards = app.store.characters().filter { $0.system == g.system }
                            if cards.isEmpty {
                                Text("本机没有 \(RpgSystem.shortLabel(g.system)) 角色卡，请先去“角色卡”页创建。")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(cards, id: \.id) { card in
                                    Button {
                                        g.guest.sit(seatId: seat.id, character: card)
                                        pickSeatForLobby = nil
                                    } label: {
                                        VStack(alignment: .leading) {
                                            Text(card.name).foregroundColor(.primary)
                                            if !card.occupation.isEmpty {
                                                Text(card.occupation).font(.caption).foregroundColor(.secondary)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .navigationTitle("选择带入的角色卡")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("取消") { pickSeatForLobby = nil } }
                        }
                    }
                }
            }
            .sheet(isPresented: $showSearch) {
                SearchLogSheet(log: state.events.filter { !covered($0) || opened.contains($0.id) }, seats: state.seats) { seq in
                    highlightedSeq = seq
                    showSearch = false
                }
            }
            .alert("孤注一掷", isPresented: Binding(
                get: { pushTargetId != nil },
                set: { if !$0 { pushTargetId = nil } }
            )) {
                TextField("描述你如何孤注一掷", text: $pushHow)
                Button("取消", role: .cancel) { pushTargetId = nil }
                Button("确定") {
                    if let id = pushTargetId {
                        let how = pushHow
                        pushTargetId = nil
                        Task {
                            do { try await table.push(checkId: id, how: how) }
                            catch { app.showError(error) }
                        }
                    }
                }
            } message: {
                Text("再次失败会带来更严重的后果。")
            }
        }
    }

    @ViewBuilder
    private func guestLobbyBar(_ g: GuestTable) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch g.guest.status {
            case .connecting:
                Text("正在连接房主…").font(.subheadline)
            case .waiting:
                Text("已连接，等待房主同意加入…").font(.subheadline)
            case .denied:
                Text("无法加入：\(g.guest.reason)").font(.subheadline).foregroundColor(.red)
            case .lobby:
                Text("请选择座位或旁观：").font(.subheadline.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(g.guest.openSeats) { os in
                            Button(os.character.map { "\(os.name)（\($0.name)）" } ?? os.name) {
                                if os.character != nil {
                                    g.guest.sit(seatId: os.id, character: nil)
                                } else {
                                    pickSeatForLobby = os
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button("旁观（不占座位）") {
                            g.guest.spectate()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            default:
                EmptyView()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.accent.opacity(0.12))
    }

    @ViewBuilder
    private func gateBanner(_ gate: GateInfo) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(gate.kind == .roll ? "需要你掷骰" : "是否花费幸运？")
                    .font(.caption.weight(.bold))
                Text(gate.text).font(.subheadline)
            }
            Spacer()
            if gate.kind == .roll {
                Button("掷骰") { table.answer(gateId: gate.id, ok: true) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            } else {
                Button("否") { table.answer(gateId: gate.id, ok: false) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("花 \(gate.cost ?? 0) 幸运") { table.answer(gateId: gate.id, ok: true) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(theme.accent.opacity(0.18))
    }

    private var composerBar: some View {
        VStack(spacing: 6) {
            // 常用检定快捷栏
            if let seat = currentSeat, let ch = seat.character {
                let pins = table.pinnedSkills(characterId: ch.id)
                if !pins.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(pins, id: \.self) { sk in
                                Button(sk) {
                                    Task {
                                        do { try await table.check(seatId: seat.id, skill: sk, extra: table.defaultCheck) }
                                        catch { app.showError(error) }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                }
            }

            ideasBar

            HStack(spacing: 8) {
                if table.mine.count > 1 {
                    Menu {
                        ForEach(table.mine, id: \.self) { id in
                            if let s = state.seat(id) {
                                Button(s.displayName) { selectedSeatId = id }
                            }
                        }
                    } label: {
                        Text(currentSeat?.displayName ?? "座位")
                            .font(.caption)
                            .lineLimit(1)
                    }
                }
                Picker("", selection: $channel) {
                    if table.isKp && selectedSeatId == Seat.kp {
                        Text("叙述").tag(Channel.narration)
                    }
                    Text("行动").tag(Channel.action)
                    Text("说话").tag(Channel.say)
                    Text("场外").tag(Channel.ooc)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 72)

                Toggle("私密", isOn: $isSecret)
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .onChange(of: isSecret) { on in
                        if on { pickWhisper([]) }
                        saveUnsent()
                    }

                Spacer()

                if let seat = currentSeat, canPonder(seat) {
                    Button {
                        ponder(seat.id)
                    } label: {
                        Image(systemName: "lightbulb")
                    }
                    .accessibilityLabel("行动灵感")
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }

                if let host = hostTable, host.canRewrite {
                    Button("换个说法") {
                        Task {
                            do { try await host.rewrite() }
                            catch { app.showError(error) }
                        }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }

                if table.busy, let host = hostTable {
                    Button("停止") { host.stop() }
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                } else {
                    Button("KP 继续") {
                        Task {
                            do { try await table.advance() }
                            catch { app.showError(error) }
                        }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 10)

            talkBar
            if !whisper.isEmpty && !validWhisper {
                HStack {
                    Text("纸条收信人或发言身份有变，请重新选择。").font(.caption)
                    Button("取消纸条") { pickWhisper([]); saveUnsent() }
                }
            }

            if dictation.listening {
                Text("正在听…文字会先放进输入框，改好再发").font(.caption).foregroundColor(.red)
            }

            HStack(alignment: .bottom, spacing: 8) {
                SafetyMenu(table: table)
                TextField("写下你的行动或对白…", text: $input, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onChange(of: input) { text in
                        saveUnsent()
                        // 自己动手改了，之后听到的不再写进来
                        if let said = spoken, text != said { endVoice() }
                    }
                micButton
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                }
                .disabled(!canSend)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .padding(.top, 6)
        .background(theme.cardBg)
    }

    /// 生成时只有喊了“等等”的人可以发送。
    private var canSend: Bool {
        if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        guard table.busy else { return true }
        return table.holder != nil && table.holder == currentSeat?.id
    }

    /// 插话和表态。窄屏放不下时可以左右滑动。
    @ViewBuilder
    private var talkBar: some View {
        if let seat = currentSeat, seat.id != Seat.kp {
            // AI 主持时打断生成；真人主持时只是示意，生成中用不上
            let canHold = table.holder == nil && table.busy == aiKp
            let canTell = aiKp && !table.busy && table.readyTargets.count >= 2 && (state.combat != nil || started)
            let near = others(seat.id)
            let canWhisper = channel != .ooc && !near.isEmpty
            if canHold || canTell || canWhisper || app.prefs.read {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if canHold { holdButton(seat.id) }
                        if app.prefs.read { quietButton }
                        if canTell { stanceButtons(seat.id) }
                        if canWhisper { whisperButton(near) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.horizontal, 10)
                }
            }
        } else if app.prefs.read {
            quietButton.buttonStyle(.bordered).controlSize(.small)
        }
    }

    // MARK: - 声音

    private static let voiceTold = "voiceNotice"

    private var quietButton: some View {
        Button { Voice.shared.stop() } label: { Label("别读了", systemImage: "speaker.slash") }
            .accessibilityHint("停下正在朗读的内容，之后的新内容照常朗读")
    }

    private var micButton: some View {
        Button {
            if dictation.listening {
                dictation.finish()
            } else if app.store.setting(Self.voiceTold, as: Bool.self) == true {
                beginVoice()
            } else {
                askVoice = true
            }
        } label: {
            Image(systemName: dictation.listening ? "stop.circle.fill" : "mic")
                .font(.system(size: 22))
                .foregroundColor(dictation.listening ? .red : theme.accent)
                .frame(width: 34, height: 34)
        }
        .accessibilityLabel(dictation.listening ? "说完了" : "说话输入")
        .accessibilityHint("转成文字后先放进输入框，改好再发")
    }

    private func beginVoice() {
        app.store.setSetting(Self.voiceTold, true)
        // 开口说话时先安静下来
        Voice.shared.stop()
        spoken = nil
        let before = input.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            do {
                try await dictation.start { text in
                    let after = before.isEmpty ? text : "\(before)\n\(text)"
                    spoken = after
                    input = after
                }
            } catch Dictation.Denied.microphone {
                voiceHelp = "没有使用麦克风的权限。可以到系统设置里为 D101 打开“麦克风”，或者直接用键盘上的听写键。"
            } catch Dictation.Denied.speech {
                voiceHelp = "没有使用语音识别的权限。可以到系统设置里为 D101 打开“语音识别”，或者直接用键盘上的听写键。"
            } catch { app.showError(error) }
        }
    }

    private func endVoice() {
        spoken = nil
        dictation.cancel()
    }

    /// 可以递纸条的人
    private func others(_ me: String) -> [Seat] { state.investigators.filter { $0.id != me } }

    private func pickWhisper(_ ids: [String]) {
        whisper = ids
        whisperCards = [:]
        for id in ids { whisperCards[id] = state.seat(id)?.character?.id }
    }

    private var validWhisper: Bool {
        guard let me = currentSeat, me.id != Seat.kp, channel != .ooc else { return false }
        return whisper.allSatisfy { id in
            guard id != me.id, let card = state.seat(id)?.character else { return false }
            return whisperCards[id] == card.id
        }
    }

    private func whisperButton(_ near: [Seat]) -> some View {
        let picked = near.filter { whisper.contains($0.id) }.map(\.displayName)
        return Button(picked.isEmpty ? "递纸条" : "悄悄告诉 \(picked.joined(separator: "、")) ✓") { showWhisper = true }
            .tint(picked.isEmpty ? Color.secondary : theme.accent)
            .accessibilityHint("只说给选中的人听。KP 始终看得到")
    }

    private func holdButton(_ seatId: String) -> some View {
        Button {
            attempt { try await table.hold(seatId: seatId, on: true) }
        } label: {
            Label(aiKp ? "等等" : "我要插话", systemImage: "hand.raised")
        }
        .accessibilityHint(aiKp ? "让主持人在下一个动作前停下，听你说完再继续。已经掷出的骰子不变" : "向 KP 示意你有话要说")
    }

    @ViewBuilder
    private func stanceButtons(_ seatId: String) -> some View {
        stanceButton(seatId, .done, "我说完了", "已说完 ✓", hint: "所有人都说完或让过后，KP 会自动继续")
        stanceButton(seatId, .pass, "这轮让过", "已让过 ✓", hint: "这轮不行动，主持人不会追着问你")
        stanceButton(seatId, .more, "还要补充", "等我补充 ✓", hint: "请大家先等等你")
        Button("请人发言") { showInvite = true }
            .accessibilityHint("请主持人找机会问问某人，不显示是谁提的")
        Text(stanceProgress(seatId))
            .font(.caption)
            .foregroundColor(.secondary)
    }

    private func stanceButton(_ seatId: String, _ stance: Stance, _ label: String, _ chosen: String, hint: String) -> some View {
        let on = table.stances[seatId] == stance
        return Button(on ? chosen : label) {
            attempt { try await table.setStance(seatId: seatId, stance: on ? nil : stance) }
        }
        .tint(on ? theme.accent : Color.secondary)
        .accessibilityHint(hint)
    }

    private func stanceProgress(_ seatId: String) -> String {
        let targets = table.readyTargets
        let ready = table.readySeats
        let count = targets.filter { ready.contains($0) }.count
        let more = state.seats.filter { $0.id != seatId && table.stances[$0.id] == .more }.map(\.displayName)
        return "已准备 \(count)/\(targets.count)" + (more.isEmpty ? "" : "，\(more.joined(separator: "、"))还要补充")
    }

    /// AI 按角色知道的事给的几个方向。点一下放进输入框，不直接发送。
    @ViewBuilder
    private var ideasBar: some View {
        if let seat = currentSeat, seat.id != Seat.kp {
            let ideas = table.ideasFor(seat.id)
            if table.pondering {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在想几个方向，你可以照常输入…").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button("不用想了") { table.stopPondering() }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, 10)
            } else if !ideas.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ideas, id: \.self) { idea in
                            Button {
                                takeIdea(idea)
                            } label: {
                                Text(idea)
                                    .font(.footnote)
                                    .multilineTextAlignment(.leading)
                                    .frame(width: 180, alignment: .leading)
                            }
                            .buttonStyle(.bordered)
                        }
                        // 加入者用完次数后不能再换
                        if !table.busy && guestTable?.guest.ideas.left != 0 {
                            Button("换一批") { ponder(seat.id) }
                                .controlSize(.small)
                        }
                        Button("收起") { table.clearIdeas() }
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
    }

    private func canPonder(_ seat: Seat) -> Bool {
        guard table.canPonder, seat.id != Seat.kp, seat.character != nil, !table.busy, !table.pondering else { return false }
        return table.ideasFor(seat.id).isEmpty && started
    }

    /// 已经有人说过话
    private var started: Bool {
        state.events.contains { e in
            if case .message = e.kind { return true }
            return false
        }
    }

    private func ponder(_ seatId: String) {
        attempt { try await table.ponder(seatId: seatId) }
    }

    /// 已经写了内容时接在后面，不丢掉。
    private func takeIdea(_ idea: String) {
        channel = .action
        let rest = input.trimmingCharacters(in: .whitespacesAndNewlines)
        input = rest.isEmpty ? idea : "\(rest)\n\(idea)"
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = table.busy || (hostTable?.roomOpen == true)
    }

    private func openRecap(_ host: HostTable, refresh: Bool) {
        showRecap = true
        recapLoading = true
        Task {
            defer { recapLoading = false }
            do {
                recapText = try await host.generateRecap(forceRefresh: refresh)
            } catch {
                recapText = Prompts.localRecap(seats: state.seats, log: state.events, viewer: table.recapViewer)
            }
        }
    }

    private func jump(_ seq: Int) {
        // 先清空，连着看同一条时也会再滚过去
        highlightedSeq = nil
        showPanels = false
        DispatchQueue.main.async { highlightedSeq = seq }
    }

    private func saveUnsent() {
        let t = input
        if t.isEmpty {
            table.unsent = nil
        } else {
            var draft = Unsent(text: t, seat: selectedSeatId, mode: channel, secret: isSecret, whisper: whisper.isEmpty ? nil : whisper)
            draft.whisperCards = whisper.isEmpty ? nil : whisperCards
            table.unsent = draft
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let seatId = currentSeat?.id ?? table.mine.first else { return }
        // 收信人变动时保留纸条和正文，反复点发送也不能变成公开发言。
        guard whisper.isEmpty || validWhisper else {
            app.alertMessage = "请重新选择纸条给谁，或先取消纸条"
            return
        }
        let to = whisper
        let mode = channel
        let secret = isSecret && mode != .ooc
        Voice.shared.stop()
        endVoice()
        input = ""
        table.unsent = nil
        Task {
            do {
                try await table.say(seatId: seatId, channel: mode, text: text, secret: secret, to: to.isEmpty ? nil : to)
            } catch {
                app.showError(error)
            }
        }
    }
}

struct IdentifiableHandout: Identifiable {
    let body: HandoutBody
    var id: String { body.handoutId }
}

func decodeDataUrlImage(_ dataUrl: String) -> UIImage? {
    guard dataUrl.lowercased().hasPrefix("data:image/"),
          let idx = dataUrl.range(of: ";base64,", options: .caseInsensitive) else { return nil }
    let b64 = String(dataUrl[idx.upperBound...])
    guard let raw = Data(base64Encoded: b64) else { return nil }
    return UIImage(data: raw)
}

struct EventRowView: View {
    let ev: GameEvent
    let seats: [Seat]
    let isKp: Bool
    let highlighted: Bool
    let canRetractEdit: Bool
    let onPush: (String) -> Void
    let onCopy: () -> Void
    let onRetractEdit: () -> Void
    let onBranchHere: (() -> Void)?
    /// 只有自己这边知道的内容，可以告诉大家
    let onShare: (() -> Void)?
    let onOpenHandout: (HandoutBody) -> Void

    var body: some View {
        Group {
            switch ev.kind {
            case .scene(let sc):
                VStack(alignment: .leading, spacing: 4) {
                    Text(sc.title + (sc.time.map { $0.isEmpty ? "" : "（\($0)）" } ?? ""))
                        .font(.headline)
                    if !sc.description.isEmpty {
                        Text(sc.description).font(.subheadline).foregroundColor(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

            case .message(let m):
                VStack(alignment: .leading, spacing: 3) {
                    if m.channel != .narration {
                        Text(m.channel == .ooc ? "场外 · \(m.speaker)" : m.speaker)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(m.channel == .ooc ? .secondary : .accentColor)
                    }
                    Text(m.channel == .say || m.channel == .npc ? "“\(m.text)”" : m.text)
                        .font(.body)
                        .italic(m.channel == .ooc)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(m.channel == .narration ? Color.clear : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            case .clue(let cl):
                VStack(alignment: .leading, spacing: 4) {
                    Label("线索 · \(cl.title)", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                    Text(cl.text).font(.subheadline)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))

            case .handout(let ho):
                Button {
                    onOpenHandout(ho)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("手书 · \(ho.title)（点击放大）", systemImage: "photo")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        if let uiImg = decodeDataUrlImage(ho.image) {
                            Image(uiImage: uiImg)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 240)
                                .cornerRadius(6)
                        }
                        if !ho.caption.isEmpty {
                            Text(ho.caption).font(.footnote).foregroundColor(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.brown.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))

            case .check(let c):
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(c.name) · \(c.pushed ? "孤注一掷 " : "")\(c.skillName)")
                            .font(.caption.weight(.semibold))
                        Text(Prompts.describeCheck(c.result) + ((c.luckSpent ?? 0) > 0 ? "（花 \(c.luckSpent!) 幸运）" : ""))
                            .font(.footnote)
                            .foregroundColor(c.result.success ? .green : .red)
                    }
                    Spacer()
                    if !c.pushed && !c.final && Rules.canPush(c.result) && c.seatId != nil {
                        Button("孤注一掷") { onPush(c.checkId) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
                .padding(8)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

            case .memory(let b):
                Text("记住了　\(Memories.line(b.memory))")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))

            default:
                let plain = Transcript.plain(ev, seats: seats)
                if !plain.isEmpty {
                    Text(plain)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(highlighted ? Color.orange : Color.clear, lineWidth: 2)
        )
        .contextMenu {
            Button(action: onCopy) {
                Label("复制文字", systemImage: "doc.on.doc")
            }
            if let onShare {
                Button(action: onShare) {
                    Label("告诉大家", systemImage: "megaphone")
                }
            }
            if canRetractEdit {
                Button(action: onRetractEdit) {
                    Label("撤回并修改", systemImage: "arrow.uturn.backward")
                }
            }
            if let onBranchHere {
                Button(action: onBranchHere) {
                    Label("从此处创建分支", systemImage: "arrow.triangle.branch")
                }
            }
        }
    }
}

struct SearchLogSheet: View {
    let log: [GameEvent]
    let seats: [Seat]
    let onSelect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                let hits = Transcript.search(log, seats: seats, query: query)
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("输入关键词搜索对话、线索、场景、检定与手书。")
                        .font(.subheadline).foregroundColor(.secondary)
                } else if hits.isEmpty {
                    Text("没有找到匹配记录。").font(.subheadline).foregroundColor(.secondary)
                } else {
                    ForEach(hits) { h in
                        Button {
                            onSelect(h.seq)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.kind).font(.caption.weight(.semibold)).foregroundColor(.accentColor)
                                Text(h.preview).font(.subheadline).foregroundColor(.primary).lineLimit(2)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索记录")
            .navigationTitle("搜索记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }
}
