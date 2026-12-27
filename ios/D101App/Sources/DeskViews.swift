import SwiftUI
import D101Core

// MARK: - 共用

/// 填几项内容的小页面。出错时留在这一页并写明原因，填好的内容不丢。
struct DeskForm<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let ok: String
    let submit: @MainActor () async throws -> Void
    let content: Content
    @State private var error = ""
    @State private var working = false

    init(title: String, ok: String, submit: @escaping @MainActor () async throws -> Void, @ViewBuilder content: () -> Content) {
        self.title = title
        self.ok = ok
        self.submit = submit
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            Form {
                if !error.isEmpty {
                    Section { Text(error).foregroundColor(.red) }
                }
                content
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ok) { run() }.disabled(working)
                }
            }
        }
    }

    private func run() {
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await submit()
                dismiss()
            } catch let e as CocError {
                error = e.message
            } catch let e {
                error = e.localizedDescription
            }
        }
    }
}

/// 两栏安全边界，新开一局和本局设置共用。
struct SafetyLimitsSection: View {
    @Binding var lines: String
    @Binding var veils: String

    var body: some View {
        Section {
            TextField("不出现的内容，例如：虐待动物、自残", text: $lines, axis: .vertical).lineLimit(1...4)
            TextField("淡化处理的内容，例如：血腥细节", text: $veils, axis: .vertical).lineLimit(1...4)
        } header: {
            Text("安全边界（可选）")
        } footer: {
            Text("AI 主持和 AI 队友都会遵守。开局后可以在“本局设置”里修改。")
        }
    }
}

/// 开桌约定里的节奏，新开一局和本局设置共用。
struct PaceSection: View {
    @Binding var pace: Pace
    var note = ""

    var body: some View {
        Section {
            Picker("每次叙述", selection: $pace.length) {
                Text("短一些").tag(PaceLength.short)
                Text("适中").tag(PaceLength.normal)
                Text("细一些").tag(PaceLength.long)
            }
            Picker("AI 队友", selection: $pace.mates) {
                Text("被叫到才开口").tag(PaceMates.quiet)
                Text("偶尔插一句").tag(PaceMates.normal)
                Text("话多一些").tag(PaceMates.lively)
            }
            Picker("主持人停顿", selection: $pace.stop) {
                Text("多停下来问").tag(PaceStop.often)
                Text("适中").tag(PaceStop.normal)
                Text("过场连着讲").tag(PaceStop.rare)
            }
        } header: {
            Text("节奏")
        } footer: {
            if !note.isEmpty { Text(note) }
        }
    }
}

/// 请主持人问问某人。只告诉主持人，不显示是谁提的。
struct InviteSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let table: GameTable
    /// 提出的人，不在名单里
    let me: String
    /// 出错原因。这一页在弹出层里，全局提示会被挡住
    @State private var message = ""

    private var others: [Seat] {
        let targets = table.readyTargets
        return table.view.state.seats.filter { $0.id != me && targets.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !message.isEmpty {
                    Section { Text(message).foregroundColor(.red) }
                }
                Section {
                    ForEach(others) { seat in
                        Button(seat.displayName) { invite(seat.id) }
                    }
                } footer: {
                    Text("主持人会在下一轮找机会让这个人参与进来，不会催促，也不显示是谁提的。")
                }
            }
            .navigationTitle("请主持人问问谁？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func invite(_ seatId: String) {
        Task { @MainActor in
            do {
                try await table.invite(seatId: seatId)
                dismiss()
                app.toastMessage = "已经告诉主持人"
            } catch {
                message = (error as? CocError)?.message ?? error.localizedDescription
            }
        }
    }
}

/// 安全牌。始终可以按，生成中也一样；不问原因，也不显示是谁按的。
struct SafetyMenu: View {
    @EnvironmentObject private var app: AppState
    let table: GameTable
    @State private var open = false

    var body: some View {
        Button {
            // 不等选好哪一种，先安静下来
            Voice.shared.stop()
            Ambient.shared.stop()
            open = true
        } label: {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 22))
                .frame(width: 34, height: 34)
        }
        .accessibilityLabel("安全牌")
        .confirmationDialog("安全牌", isPresented: $open, titleVisibility: .visible) {
            if !table.view.state.paused {
                Button("暂停：先停下来，等大家准备好") { press(.pause) }
            }
            Button("淡化：一两句话带过，不写细节") { press(.soften) }
            Button("跳过：直接到之后的场景") { press(.skip) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("随时可以按，不需要说明理由，记录里不写是谁")
        }
    }

    private func press(_ kind: SafetyKind) {
        Task { @MainActor in
            do { try await table.safety(kind) } catch { app.showError(error) }
        }
    }
}

/// 有人按了暂停时的提示。
struct PausedBanner: View {
    @EnvironmentObject private var app: AppState
    let table: GameTable

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill").foregroundColor(.orange)
            Text("有人按了“暂停”。先歇一会儿，准备好了再继续，不用问是谁或为什么。").font(.footnote)
            Spacer(minLength: 0)
            if !table.isSpectator {
                Button("继续") {
                    Task { @MainActor in
                        do { try await table.safety(.resume) } catch { app.showError(error) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.15))
    }
}

/// 剩余时间，自己刷新。
struct CountdownText: View {
    let countdown: Countdown
    var font: Font = .body

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 0.5)) { _ in
            let left = countdown.left
            Text(left > 0 ? String(format: "%d:%02d", left / 60, left % 60) : "时间到")
                .font(font.monospacedDigit())
                .foregroundColor(left > 10 ? .primary : .red)
        }
    }
}

/// 画成扇形的进度钟。
struct ClockFace: View {
    let clock: GameClock
    let accent: Color

    var body: some View {
        Canvas { ctx, size in
            let r = min(size.width, size.height) / 2 - 1.5
            let mid = CGPoint(x: size.width / 2, y: size.height / 2)
            let disk = Path(ellipseIn: CGRect(x: mid.x - r, y: mid.y - r, width: r * 2, height: r * 2))
            ctx.fill(disk, with: .color(Color.secondary.opacity(0.18)))
            let total = Double(max(1, clock.size))
            if clock.full {
                ctx.fill(disk, with: .color(.red))
            } else if clock.filled > 0 {
                var slice = Path()
                slice.move(to: mid)
                slice.addArc(center: mid, radius: r, startAngle: .degrees(-90), endAngle: .degrees(360 * Double(clock.filled) / total - 90), clockwise: false)
                slice.closeSubpath()
                ctx.fill(slice, with: .color(accent))
            }
            var spokes = Path()
            for i in 0..<clock.size {
                let a = 2 * Double.pi * Double(i) / total
                spokes.move(to: mid)
                spokes.addLine(to: CGPoint(x: mid.x + r * CGFloat(sin(a)), y: mid.y - r * CGFloat(cos(a))))
            }
            ctx.stroke(spokes, with: .color(Color(UIColor.systemBackground)), lineWidth: 1.5)
            ctx.stroke(disk, with: .color(.secondary), lineWidth: 1.5)
        }
        .accessibilityElement()
        .accessibilityLabel("\(clock.title) \(clock.filled)/\(clock.size)")
    }
}

// MARK: - 桌面

enum DeskSheet: Identifiable {
    case newClock
    case editClock(Posted<GameClock>)
    case tables
    case vote
    /// 空表示新增
    case houseRule(HouseRuleBody?)
    case split
    /// 空表示新增
    case prop(Posted<SceneProp>?)

    var id: String {
        switch self {
        case .newClock: return "new"
        case .editClock(let p): return "clock:\(p.value.id)"
        case .tables: return "tables"
        case .vote: return "vote"
        case .houseRule(let r): return "rule:\(r?.ruleId ?? "")"
        case .split: return "split"
        case .prop(let p): return "prop:\(p?.value.id ?? "")"
        }
    }
}

struct DeskSheetView: View {
    let host: HostTable
    let sheet: DeskSheet

    var body: some View {
        switch sheet {
        case .newClock: ClockForm(host: host, old: nil)
        case .editClock(let p): ClockForm(host: host, old: p)
        case .tables: ChooseTablesForm(host: host)
        case .vote: VoteForm(host: host)
        case .houseRule(let r): HouseRuleForm(host: host, old: r)
        case .split: SplitForm(host: host)
        case .prop(let p): PropForm(host: host, old: p, onMap: false)
        }
    }
}

/// “本局详情”里的桌面：分头行动、投票、倒计时、进度钟、眼前的物件、桌规、随机表与牌堆、环境声。
struct DeskTab: View {
    let table: GameTable
    let host: HostTable?
    /// 局面每次变化都会递增，靠它刷新
    let version: Int
    @Binding var sheet: DeskSheet?
    @State private var timerTitle = ""
    @State private var minutes = 5
    /// 刚抽到的结果或出错原因。这一页在弹出层里，全局提示会被挡住
    @State private var message = ""

    private var state: GameState { table.view.state }
    private var canEditProps: Bool { host != nil && table.isKp }
    /// 共用屏幕时，只有一部分人知道的不列出来
    private var props: [Posted<SceneProp>] { state.propsHere.filter { !table.shared || $0.vis == .public } }

    var body: some View {
        if !message.isEmpty { Section { Text(message) } }
        if host != nil && state.investigators.count > 1 { splitSection }
        if state.vote != nil || host != nil { voteSection }
        if table.timer != nil || host != nil { timerSection }
        if !state.clocks.isEmpty || host != nil { clockSection }
        if !props.isEmpty || canEditProps { propSection }
        if !state.houseRules.isEmpty || host != nil { ruleSection }
        if let host {
            tableSection(host)
        } else if state.vote == nil && table.timer == nil && state.clocks.isEmpty && state.houseRules.isEmpty && props.isEmpty {
            Text("桌面还是空的。房主可以放上进度钟和倒计时，或发起投票。").font(.subheadline).foregroundColor(.secondary)
        }
        AmbientSection()
    }

    private func attempt(_ run: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await run() } catch { message = (error as? CocError)?.message ?? error.localizedDescription }
        }
    }

    private func act(_ name: String, _ args: [String: JsonValue]) {
        guard let host else { return }
        attempt { _ = try await host.session.act(name: name, args: args) }
    }

    // MARK: 分头行动

    @ViewBuilder
    private var splitSection: some View {
        if let split = state.split {
            Section("分头行动") {
                ForEach(split.groups) { g in groupRow(g, here: g.id == split.focus) }
                HStack {
                    Button("会合") { act("split_party", ["action": .string("join")]) }
                    Button("重新分组") { sheet = .split }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } else {
            Section {
                Button { sheet = .split } label: { Label("分组", systemImage: "arrow.triangle.branch") }
            } header: {
                Text("分头行动")
            } footer: {
                Text("队伍分开后，各组只看得到自己这边的事。AI 主持也会自己分组和切换。")
            }
        }
    }

    private func groupRow(_ g: PartyGroup, here: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(g.title).font(.headline)
                Text(g.seats.map { state.seat($0)?.displayName ?? $0 }.joined(separator: "、")).font(.caption).foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            if here {
                Text("镜头在这里").font(.caption).foregroundColor(.secondary)
            } else {
                Button("切到这组") { act("split_party", ["action": .string("focus"), "to": .string(g.id)]) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("切到\(g.title)")
            }
        }
    }

    // MARK: 投票

    @ViewBuilder
    private var voteSection: some View {
        if let v = state.vote {
            Section("投票") {
                Text(v.title).font(.headline)
                ForEach(voters) { seat in ballot(v, seat) }
                if voters.isEmpty { Text(v.options.joined(separator: "、")) }
                Text(progress).font(.caption).foregroundColor(.secondary)
                if let host {
                    HStack {
                        Button("现在公布") { attempt { try await host.endVote() } }
                        Button("作废") { attempt { try await host.endVote(cancel: true) } }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        } else {
            Section {
                Button { sheet = .vote } label: { Label("发起投票", systemImage: "checkmark.square") }
            } header: {
                Text("投票")
            } footer: {
                Text("真人玩家各投一票，人到齐后公布票数，并告诉主持人。")
            }
        }
    }

    private var voters: [Seat] {
        state.seats.filter { $0.id != Seat.kp && $0.character != nil && table.mine.contains($0.id) }
    }

    private var progress: String {
        guard let b = table.ballots else { return "等待投票" }
        return "已投 \(b.count)/\(b.total) 人。结束前只显示人数，可以改投。"
    }

    private func ballot(_ v: VoteBody, _ seat: Seat) -> some View {
        let mine = table.castBy(voteId: v.voteId, seatId: seat.id)
        return VStack(alignment: .leading, spacing: 6) {
            if voters.count > 1 { Text(seat.displayName).font(.caption).foregroundColor(.secondary) }
            ForEach(v.options.indices, id: \.self) { i in
                Button {
                    attempt { try await table.cast(seatId: seat.id, voteId: v.voteId, option: i) }
                } label: {
                    HStack {
                        Text(v.options[i])
                        Spacer()
                        if mine == i { Image(systemName: "checkmark") }
                    }
                }
                .buttonStyle(.bordered)
                .tint(mine == i ? Color.green : Color.accentColor)
                .accessibilityLabel("\(seat.displayName)投\(v.options[i])\(mine == i ? "，已选" : "")")
            }
        }
    }

    // MARK: 倒计时

    @ViewBuilder
    private var timerSection: some View {
        if let c = table.timer {
            Section("倒计时") {
                HStack {
                    Text(c.title).foregroundColor(.secondary)
                    Spacer()
                    CountdownText(countdown: c, font: .title2)
                    if let host {
                        Button("停止") { host.stopTimer() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        } else {
            Section {
                TextField("名称（可以不填）", text: $timerTitle)
                Stepper("\(minutes) 分钟", value: $minutes, in: 1...600)
                Button("开始计时") {
                    attempt { try host?.startTimer(title: timerTitle, seconds: minutes * 60) }
                }
            } header: {
                Text("倒计时")
            } footer: {
                Text("现实时间，所有人都会看到。")
            }
        }
    }

    // MARK: 进度钟

    private var clockSection: some View {
        Section {
            ForEach(state.clocks, id: \.value.id) { p in clockRow(p) }
            if host != nil {
                Button { sheet = .newClock } label: { Label("新建进度钟", systemImage: "plus") }
            }
        } header: {
            Text("进度钟")
        } footer: {
            if state.clocks.isEmpty { Text("用几格进度表示正在逼近的事，例如“仪式完成”“追兵赶到”。AI 主持也会自己用。") }
        }
    }

    private func clockNote(_ p: Posted<GameClock>) -> String {
        let c = p.value
        var out = "\(c.filled)/\(c.size)"
        if c.full { out += "，已满" }
        if c.eachRound > 0 { out += "　每轮 +\(c.eachRound)" }
        if c.eachScene > 0 { out += "　每换场景 +\(c.eachScene)" }
        if c.eachDay > 0 { out += "　每天 +\(c.eachDay)" }
        if p.vis == .kp { out += "　仅 KP" }
        return out
    }

    private func clockRow(_ p: Posted<GameClock>) -> some View {
        let c = p.value
        return HStack(spacing: 10) {
            ClockFace(clock: c, accent: .accentColor).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.headline)
                Text(clockNote(p)).font(.caption).foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            if host != nil {
                Button { advance(c, -1) } label: { Image(systemName: "minus") }.accessibilityLabel("\(c.title)退一格")
                Button { advance(c, 1) } label: { Image(systemName: "plus") }.accessibilityLabel("\(c.title)进一格")
                Button { sheet = .editClock(p) } label: { Image(systemName: "ellipsis") }.accessibilityLabel("修改\(c.title)")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func advance(_ c: GameClock, _ by: Int) {
        act("clock", ["action": .string("advance"), "title": .string(c.id), "by": .number(Double(by))])
    }

    // MARK: 眼前的物件

    private var propSection: some View {
        Section {
            ForEach(props, id: \.value.id) { p in propRow(p) }
            if canEditProps {
                Button { sheet = .prop(nil) } label: { Label("添加", systemImage: "plus") }
                    .accessibilityLabel("添加物件")
            }
        } header: {
            Text("眼前的物件")
        } footer: {
            if props.isEmpty { Text("不用地图时，把能动手的东西记在这里，例如拉下的电闸、翻倒的推车。") }
        }
    }

    private func propRow(_ p: Posted<SceneProp>) -> some View {
        HStack(spacing: 10) {
            Text("\(p.value.line)\(p.vis == .kp ? "（玩家还没发现）" : "")")
            Spacer(minLength: 0)
            if canEditProps {
                Button { sheet = .prop(p) } label: { Image(systemName: "pencil") }.accessibilityLabel("修改\(p.value.name)")
                Button { act("prop", ["name": .string(p.value.id), "remove": .bool(true)]) } label: { Image(systemName: "trash") }
                    .accessibilityLabel("移除\(p.value.name)")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: 桌规

    private var ruleSection: some View {
        Section {
            ForEach(state.houseRules) { r in ruleRow(r) }
            if host != nil {
                Button { sheet = .houseRule(nil) } label: { Label("添加", systemImage: "plus") }
                    .accessibilityLabel("添加桌规")
            }
        } header: {
            Text("桌规")
        } footer: {
            if state.houseRules.isEmpty { Text("临时裁定过的事可以记在这里，以后照同样的办法处理。") }
        }
    }

    private func ruleRow(_ r: HouseRuleBody) -> some View {
        HStack(spacing: 10) {
            Text(r.text)
            Spacer(minLength: 0)
            if host != nil {
                Button { sheet = .houseRule(r) } label: { Image(systemName: "pencil") }.accessibilityLabel("修改桌规：\(r.text)")
                Button { act("house_rule", ["id": .string(r.ruleId), "remove": .bool(true)]) } label: { Image(systemName: "trash") }.accessibilityLabel("删掉桌规：\(r.text)")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: 随机表与牌堆

    private func tableSection(_ host: HostTable) -> some View {
        Section {
            ForEach(host.library.tables) { t in tableRow(host, t) }
            Button { sheet = .tables } label: { Label("放到桌上", systemImage: "plus") }
        } header: {
            Text("随机表与牌堆")
        } footer: {
            if host.library.tables.isEmpty { Text("从资料库里挑几张放到桌上。结果由程序掷出，AI 主持也能抽，但不能指定结果。") }
        }
    }

    private func tableRow(_ host: HostTable, _ t: RandomTable) -> some View {
        let left = t.deck ? t.left(Desk.drawn(host.session.state.events, t.id)).count : 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(t.title).font(.headline)
                Spacer()
                Text(t.deck ? "剩 \(left) / \(t.cards) 张" : t.dice).font(.caption).foregroundColor(.secondary)
            }
            HStack {
                Button(t.deck ? "抽牌" : "抽表") { draw(t, hidden: false) }.accessibilityLabel("抽\(t.title)")
                if table.isKp {
                    Button("暗抽") { draw(t, hidden: true) }.accessibilityLabel("暗抽\(t.title)")
                }
                if t.deck && left < t.cards {
                    Button("洗牌") { act("draw_table", ["table": .string(t.id), "count": .number(0), "shuffle": .bool(true)]) }
                        .accessibilityLabel("洗牌\(t.title)")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func draw(_ t: RandomTable, hidden: Bool) {
        guard let host else { return }
        attempt {
            let text = try await host.session.act(name: "draw_table", args: ["table": .string(t.id), "hidden": .bool(hidden)])
            // 记录在另一页，先在这里告诉结果
            message = text
        }
    }
}

private struct ClockForm: View {
    @Environment(\.dismiss) private var dismiss
    let host: HostTable
    let old: Posted<GameClock>?
    @State private var title = ""
    @State private var size: Int
    @State private var each: Int
    @State private var scene: Int
    @State private var day: Int
    @State private var hidden: Bool
    @State private var failed = ""

    init(host: HostTable, old: Posted<GameClock>?) {
        self.host = host
        self.old = old
        _size = State(initialValue: old?.value.size ?? 6)
        _each = State(initialValue: old?.value.eachRound ?? 0)
        _scene = State(initialValue: old?.value.eachScene ?? 0)
        _day = State(initialValue: old?.value.eachDay ?? 0)
        _hidden = State(initialValue: old.map { $0.vis == .kp } ?? host.isKp)
    }

    var body: some View {
        DeskForm(title: old?.value.title ?? "新建进度钟", ok: old == nil ? "新建" : "保存", submit: save) {
            Section {
                if old == nil { TextField("名称", text: $title) }
                Stepper("格数：\(size)", value: $size, in: 2...24)
                Stepper("战斗每轮自动推进：\(each)", value: $each, in: 0...24)
                Stepper("每换一次场景自动推进：\(scene)", value: $scene, in: 0...24)
                Stepper("故事里每天自动推进：\(day)", value: $day, in: 0...24)
                if host.isKp { Toggle("只有 KP 能看到", isOn: $hidden) }
            } footer: {
                Text("公开的钟，名称玩家也能看到。")
            }
            if let old {
                Section {
                    Button("移除这个钟", role: .destructive) { remove(old.value.id) }
                } footer: {
                    if !failed.isEmpty { Text(failed).foregroundColor(.red) }
                }
            }
        }
        .presentationDetents([.medium])
    }

    @MainActor
    private func save() async throws {
        let args: [String: JsonValue] = [
            "action": .string(old == nil ? "start" : "edit"), "title": .string(old?.value.id ?? title),
            "size": .number(Double(size)), "each_round": .number(Double(each)), "each_scene": .number(Double(scene)),
            "each_day": .number(Double(day)), "hidden": .bool(hidden),
        ]
        _ = try await host.session.act(name: "clock", args: args)
    }

    private func remove(_ id: String) {
        Task { @MainActor in
            do {
                _ = try await host.session.act(name: "clock", args: ["action": .string("remove"), "title": .string(id)])
                dismiss()
            } catch { failed = (error as? CocError)?.message ?? error.localizedDescription }
        }
    }
}

private struct ChooseTablesForm: View {
    @EnvironmentObject private var app: AppState
    let host: HostTable
    @State private var all: [RandomTable] = []
    @State private var picked = Set<String>()
    @State private var failed = ""

    var body: some View {
        DeskForm(title: "放到桌上", ok: "确定", submit: save) {
            Section {
                if all.isEmpty {
                    Button("载入示例") {
                        do {
                            try app.store.installTables()
                            all = app.store.tables()
                        } catch { failed = error.localizedDescription }
                    }
                }
                ForEach(all) { t in
                    Toggle(isOn: Binding(get: { picked.contains(t.id) }, set: { on in
                        if on { picked.insert(t.id) } else { picked.remove(t.id) }
                    })) {
                        VStack(alignment: .leading) {
                            Text(t.title)
                            Text(t.deck ? "牌堆，\(t.cards) 张" : t.dice).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
            } footer: {
                Text(failed.isEmpty ? "放上去的随机表和牌堆，AI 主持也能抽。内容可以在“资料库 → 随机表”里编辑。" : failed)
            }
        }
        .onAppear {
            all = app.store.tables()
            picked = Set(host.game.tableIds ?? [])
        }
    }

    @MainActor
    private func save() async throws {
        var next = host.game
        next.tableIds = all.map(\.id).filter { picked.contains($0) }
        try host.updateGame(next)
    }
}

private struct VoteForm: View {
    let host: HostTable
    @State private var title = ""
    @State private var options = ""

    var body: some View {
        DeskForm(title: "发起投票", ok: "开始", submit: save) {
            Section("要决定什么") {
                TextField("例如：现在就下地窖，还是等天亮？", text: $title, axis: .vertical).lineLimit(1...3)
            }
            Section {
                TextEditor(text: $options).frame(minHeight: 100)
            } header: {
                Text("选项，每行一个")
            } footer: {
                Text("2–8 个不同的选项。")
            }
        }
    }

    @MainActor
    private func save() async throws {
        try await host.startVote(title: title, options: options.components(separatedBy: "\n"))
    }
}

// MARK: - 随机表编辑

/// 编辑一张随机表或牌堆。
struct RandomTableView: View {
    @EnvironmentObject private var app: AppState
    let old: RandomTable?
    @State private var title: String
    @State private var deck: Bool
    @State private var text: String

    init(old: RandomTable?, title: String = "", text: String = "") {
        self.old = old
        _title = State(initialValue: old?.title ?? title)
        _deck = State(initialValue: old?.deck ?? false)
        _text = State(initialValue: old?.toText() ?? text)
    }

    private var hint: String {
        deck
            ? "每行一张牌。同一种有几张时，在行尾写“×3”。抽出的牌不放回，抽完自动重洗。"
            : "每行一条，会自动编号并决定用什么骰子。要指定范围就写“1-3：雨”；不是单个骰子时，第一行写“骰子：2D6”。行尾写“×3”表示占三份。"
    }

    var body: some View {
        DeskForm(title: old == nil ? "新建随机表" : "编辑随机表", ok: "保存", submit: save) {
            Section {
                TextField("名称", text: $title)
                Picker("类型", selection: $deck) {
                    Text("随机表").tag(false)
                    Text("牌堆").tag(true)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("名称玩家和 AI 主持都能看到。")
            }
            Section {
                TextEditor(text: $text).frame(minHeight: 260).accessibilityLabel("随机表内容")
            } header: {
                Text("内容")
            } footer: {
                Text(hint)
            }
        }
        .interactiveDismissDisabled()
    }

    @MainActor
    private func save() async throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.count > 60 { throw CocError("请填写名称（1–60 字）") }
        var made = try RandomTable.parse(text, deck: deck, id: old?.id ?? CocChars.newId(), title: name)
        made.createdAt = old?.createdAt ?? Store.nowMs()
        try app.store.save(made)
        app.refresh()
        app.toastMessage = "已保存"
    }
}
