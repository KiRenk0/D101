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
        state.events.filter { e in
            if case .seat = e.kind { return false }
            if case .status(let b) = e.kind, b.note.isEmpty { return false }
            if case .stash(let b) = e.kind, b.note.isEmpty { return false }
            if case .map(let b) = e.kind { return b.note != nil }
            if case .wall = e.kind { return false }
            if case .clock(let b) = e.kind, b.note.isEmpty { return false }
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

        if let scene = state.scene {
            HStack {
                Image(systemName: "mappin.and.ellipse").font(.caption)
                Text(scene.title).font(.caption.weight(.semibold))
                if let t = scene.time, !t.isEmpty {
                    Text("· \(t)").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if let cb = state.combat, cb.order.indices.contains(cb.turn) {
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
                Task {
                    do {
                        if let old = try await host.retractLastMessage(by: ev.by) {
                            input = old
                            selectedSeatId = ev.by
                            saveUnsent()
                            app.toastMessage = "已撤回，原文已放回输入框"
                        }
                    } catch { app.showError(error) }
                }
            },
            onBranchHere: branchFn,
            onOpenHandout: { ho in zoomedHandout = ho }
        )
        .id(ev.seq)
    }

    private var timelineView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visibleEvents) { ev in
                        eventRow(ev)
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
                }
                .padding(10)
                .frame(maxWidth: .infinity)
                .background(theme.cardBg)
            }
        }
    }

    var body: some View {
        NavigationStack {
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
                } else {
                    selectedSeatId = table.mine.first ?? ""
                }
                updateIdleTimer()
            }
            .onDisappear {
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
            .sheet(isPresented: $showPanels) {
                PlayPanelsView(table: table, hostTable: hostTable, version: table.version)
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
                SearchLogSheet(log: state.events, seats: state.seats) { seq in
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

                Spacer()

                if let host = hostTable, let seat = currentSeat, canPonder(host, seat) {
                    Button {
                        ponder(host, seat.id)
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

                if table.readyTargets.count >= 2, let seat = currentSeat, seat.id != Seat.kp {
                    let isReady = table.readySeats.contains(seat.id)
                    Button(isReady ? "已说完" : "我说完了") {
                        Task {
                            do { try await table.setReady(seatId: seat.id, ready: !isReady) }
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

            HStack(alignment: .bottom, spacing: 8) {
                SafetyMenu(table: table)
                TextField("写下你的行动或对白…", text: $input, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onChange(of: input) { _ in saveUnsent() }
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                }
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || table.busy)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .padding(.top, 6)
        .background(theme.cardBg)
    }

    /// AI 按角色知道的事给的几个方向。点一下放进输入框，不直接发送。
    @ViewBuilder
    private var ideasBar: some View {
        if let host = hostTable, let seat = currentSeat, seat.id != Seat.kp {
            let ideas = host.ideasFor(seat.id)
            if host.pondering {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在想几个方向，你可以照常输入…").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button("不用想了") { host.stopPondering() }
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
                        if !host.busy {
                            Button("换一批") { ponder(host, seat.id) }
                                .controlSize(.small)
                        }
                        Button("收起") { host.clearIdeas() }
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
    }

    private func canPonder(_ host: HostTable, _ seat: Seat) -> Bool {
        guard seat.id != Seat.kp, seat.character != nil, !host.busy, !host.pondering else { return false }
        guard host.ideasFor(seat.id).isEmpty else { return false }
        return state.events.contains { e in
            if case .message = e.kind { return true }
            return false
        }
    }

    private func ponder(_ host: HostTable, _ seatId: String) {
        Task {
            do { try await host.ponder(seatId: seatId) }
            catch { app.showError(error) }
        }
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
                recapText = Prompts.localRecap(seats: state.seats, log: state.events, viewer: table.isKp ? Seat.kp : (table.mine.first ?? "viewer"))
            }
        }
    }

    private func saveUnsent() {
        let t = input
        if t.isEmpty {
            table.unsent = nil
        } else {
            table.unsent = Unsent(text: t, seat: selectedSeatId, mode: channel, secret: isSecret)
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let seatId = currentSeat?.id ?? table.mine.first else { return }
        input = ""
        table.unsent = nil
        Task {
            do {
                try await table.say(seatId: seatId, channel: channel, text: text, secret: isSecret)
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
