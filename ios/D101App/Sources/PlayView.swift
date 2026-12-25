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
    @State private var searchQuery = ""
    @State private var highlightedSeq: Int?
    @State private var pushTargetId: String?
    @State private var pushHow = ""
    @State private var nowTick = Date()

    private var theme: D101Theme { D101Theme.palette(for: app.prefs.theme, scheme: scheme) }
    private var state: GameState { table.view.state }
    private var currentSeat: Seat? {
        if let s = state.seat(selectedSeatId), table.mine.contains(s.id) { return s }
        if let first = table.mine.first { return state.seat(first) }
        return nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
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

                // 事件时间线
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            let events = state.events.filter { e in
                                if case .seat = e.kind { return false }
                                if e.isSummary || e.isAssistant { return table.isKp }
                                return true
                            }
                            ForEach(events) { ev in
                                EventRowView(ev: ev, seats: state.seats, isKp: table.isKp, highlighted: highlightedSeq == ev.seq) { checkId in
                                    pushTargetId = checkId
                                    pushHow = ""
                                } onCopy: {
                                    UIPasteboard.general.string = Transcript.plain(ev, seats: state.seats)
                                    app.toastMessage = "已复制"
                                }
                                .id(ev.seq)
                            }

                            // 流式输出草稿
                            if let draft = table.draft, !draft.text.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(draft.isPrivate ? "助理（仅 KP）" : "KP 正在输入…")
                                        .font(.caption2)
                                        .foregroundColor(theme.accent)
                                    Text(draft.text)
                                        .font(.body)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 10))
                                .id("draft")
                            }

                            // 等待进度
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

                            // 就地错误与重试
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
                        if let last = state.events.last?.seq {
                            withAnimation { proxy.scrollTo(last, anchor: .bottom) }
                        }
                    }
                    .onChange(of: highlightedSeq) { seq in
                        if let seq {
                            withAnimation { proxy.scrollTo(seq, anchor: .center) }
                        }
                    }
                }
                .background(theme.paperBg)

                // 等待真人掷骰或花费幸运
                if let gate = table.gates.first {
                    gateBanner(gate)
                }

                // 输入区
                if !table.isSpectator {
                    composerBar
                } else {
                    Text("旁观模式（只读，不占座位）")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .background(theme.cardBg)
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
            }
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
                PlayPanelsView(table: table, hostTable: hostTable)
                    .environmentObject(app)
            }
            .sheet(isPresented: $showKpTools) {
                if let host = hostTable {
                    KpToolsView(table: host)
                        .environmentObject(app)
                }
            }
            .sheet(isPresented: $showSettle) {
                SettleView(table: table)
                    .environmentObject(app)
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
                                let card = app.store.characters().first(where: { $0.system == g.system })
                                g.guest.sit(seatId: os.id, character: os.character == nil ? card : nil)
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

struct EventRowView: View {
    let ev: GameEvent
    let seats: [Seat]
    let isKp: Bool
    let highlighted: Bool
    let onPush: (String) -> Void
    let onCopy: () -> Void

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
                VStack(alignment: .leading, spacing: 6) {
                    Label("手书 · \(ho.title)", systemImage: "photo")
                        .font(.subheadline.weight(.semibold))
                    if let uiImg = decodeDataUrlImage(ho.image) {
                        Image(uiImage: uiImg)
                            .resizable()
                            .scaledToFit()
                            .cornerRadius(6)
                    }
                    if !ho.caption.isEmpty {
                        Text(ho.caption).font(.footnote).foregroundColor(.secondary)
                    }
                }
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
        }
    }

    private func decodeDataUrlImage(_ dataUrl: String) -> UIImage? {
        guard dataUrl.lowercased().hasPrefix("data:image/"),
              let idx = dataUrl.range(of: ";base64,", options: .caseInsensitive) else { return nil }
        let b64 = String(dataUrl[idx.upperBound...])
        guard let raw = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: raw)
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
