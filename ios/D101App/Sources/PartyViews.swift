import SwiftUI
import D101Core

/// 选择纸条给谁。
struct WhisperSheet: View {
    @Environment(\.dismiss) private var dismiss
    let others: [Seat]
    let done: ([String]) -> Void
    @State private var picked: Set<String>

    init(others: [Seat], now: [String], done: @escaping ([String]) -> Void) {
        self.others = others
        self.done = done
        _picked = State(initialValue: Set(now))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(others) { seat in
                        Toggle(seat.displayName, isOn: Binding(get: { picked.contains(seat.id) }, set: { on in
                            if on { picked.insert(seat.id) } else { picked.remove(seat.id) }
                        }))
                    }
                } footer: {
                    Text("之后发出的话只有选中的人和 KP 能看到，直到你取消选择。")
                }
            }
            .navigationTitle("递纸条")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        done(others.map(\.id).filter { picked.contains($0) })
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 分组：给每名角色选一组。
@MainActor
struct SplitForm: View {
    let host: HostTable
    @State private var titles: [String]
    /// 每名角色在第几组，从 0 开始
    @State private var places: [String: Int]

    init(host: HostTable) {
        self.host = host
        let old = host.session.state.split
        var names = old?.groups.map(\.title) ?? ["第一组", "第二组"]
        while names.count < 4 { names.append("") }
        var at: [String: Int] = [:]
        for (i, seat) in host.session.state.investigators.enumerated() {
            at[seat.id] = old?.groups.firstIndex { $0.seats.contains(seat.id) } ?? (i == 0 ? 0 : 1)
        }
        _titles = State(initialValue: names)
        _places = State(initialValue: at)
    }

    private var people: [Seat] { host.session.state.investigators }

    var body: some View {
        DeskForm(title: "分头行动", ok: "分组", submit: save) {
            Section {
                ForEach(0..<4, id: \.self) { i in
                    TextField("第 \(i + 1) 组的名字\(i > 1 ? "，用不到就留空" : "")", text: $titles[i])
                }
            } header: {
                Text("组名")
            } footer: {
                Text("之后各组只看得到自己这边的内容。组名所有人都能看到，不要剧透。分头时不能改动共用的地图。")
            }
            Section("谁在哪组") {
                ForEach(people) { p in
                    Picker(p.displayName, selection: Binding(get: { places[p.id] ?? 0 }, set: { places[p.id] = $0 })) {
                        ForEach(0..<4, id: \.self) { i in Text("第 \(i + 1) 组").tag(i) }
                    }
                }
            }
        }
    }

    private func save() async throws {
        var groups: [JsonValue] = []
        for i in 0..<4 {
            let members = people.filter { (places[$0.id] ?? 0) == i }.map { JsonValue.string($0.id) }
            if members.isEmpty { continue }
            groups.append(.object(["title": .string(titles[i]), "members": .array(members)]))
        }
        try await host.session.act(name: "split_party", args: ["action": .string("split"), "groups": .array(groups)])
    }
}

/// 公共桌面：摆在大家都看得到的屏幕上，只显示公开内容。可以平铺在桌上，也可以隔空播放。
struct PublicTableView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let table: GameTable
    let host: HostTable?
    /// 局面每次变化都会递增，靠它刷新
    let version: Int

    @StateObject private var stage = MapStage()
    @State private var shown: GameState?
    @State private var seen = -1

    private var theme: D101Theme { D101Theme.palette(for: app.prefs.theme, scheme: scheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let s = shown {
                    heading(s)
                    if let split = s.split { Text(split.note).font(.title3.weight(.semibold)).foregroundColor(theme.accent) }
                    if !s.clocks.isEmpty { clocks(s) }
                    if let fight = s.combat, fight.order.indices.contains(fight.turn) {
                        Text("第 \(fight.round) 轮，轮到 \(fight.order[fight.turn].name)").font(.title2.weight(.semibold))
                    }
                    if let board = s.board { map(board) }
                    if let last = s.handoutList.last { handout(last.body) }
                    ForEach(recent(s)) { ev in line(ev, s) }
                }
            }
            .padding(28)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(theme.paperBg.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundColor(.secondary).padding(14)
            }
            .accessibilityLabel("关闭公共桌面")
        }
        .onAppear { refresh() }
        .onChange(of: version) { _ in refresh() }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = table.busy || host?.roomOpen == true }
    }

    /// 生成时每个字都会触发一次，只在记录有变化时重新整理。
    private func refresh() {
        // 摊在桌上时不要自己熄屏
        UIApplication.shared.isIdleTimerDisabled = true
        let newest = table.view.log.last?.seq ?? 0
        if seen == newest { return }
        seen = newest
        shown = table.publicView().state
    }

    @ViewBuilder
    private func heading(_ s: GameState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(s.scene?.title ?? table.title).font(.system(size: 34, weight: .bold))
            if let time = s.scene?.time, !time.isEmpty { Text(time).font(.title3).foregroundColor(.secondary) }
            if let about = s.scene?.description, !about.isEmpty { Text(about).font(.title3) }
        }
    }

    private func clocks(_ s: GameState) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 20) {
                ForEach(s.clocks, id: \.value.id) { p in
                    HStack(spacing: 8) {
                        ClockFace(clock: p.value, accent: theme.accent).frame(width: 54, height: 54)
                        Text("\(p.value.title) \(p.value.filled)/\(p.value.size)").font(.headline)
                    }
                }
            }
        }
    }

    private func map(_ board: MapState) -> some View {
        MapCanvasView(state: board, stage: stage, theme: theme, label: "公共地图", look: { t in
            TokenLook(color: t.seatId == nil ? .red : theme.accent)
        })
        .frame(height: 420)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func handout(_ h: HandoutBody) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(h.title).font(.title2.weight(.semibold))
            if let img = decodeDataUrlImage(h.image) {
                Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: 460)
            }
            if !h.caption.isEmpty { Text(h.caption).font(.body) }
        }
    }

    /// 最近发生的几件事。
    private func recent(_ s: GameState) -> [GameEvent] {
        s.events.filter { e in
            switch e.kind {
            case .message(let m): return m.channel != .ooc
            case .roll, .check, .test, .san, .draw, .clue: return true
            default: return false
            }
        }.suffix(5).map { $0 }
    }

    @ViewBuilder
    private func line(_ ev: GameEvent, _ s: GameState) -> some View {
        if case .message(let m) = ev.kind {
            Text(m.channel == .narration ? m.text : Transcript.plain(ev, seats: s.seats)).font(.title3)
        } else {
            Text(Transcript.plain(ev, seats: s.seats)).font(.headline)
        }
    }
}
