import SwiftUI
import D101Core

enum JourneySheet: Identifiable {
    case days
    /// 空表示新增
    case place(RegionPlace?)
    case route(RegionPlace)
    case base(HomeBase?)
    case guests(HomeBase)
    case items(HomeBase, Seat)
    case arrange(Seat)

    var id: String {
        switch self {
        case .days: return "days"
        case .place(let p): return "place:\(p?.id ?? "")"
        case .route(let p): return "route:\(p.id)"
        case .base(let b): return "base:\(b?.id ?? "")"
        case .guests(let b): return "guests:\(b.id)"
        case .items(let b, let s): return "items:\(b.id):\(s.id)"
        case .arrange(let s): return "arrange:\(s.id)"
        }
    }
}

struct JourneySheetView: View {
    let table: GameTable
    let host: HostTable?
    let sheet: JourneySheet

    var body: some View {
        if case .items(let b, let seat) = sheet {
            BaseItemsView(table: table, base: b, seat: seat)
        } else if let host {
            switch sheet {
            case .days: PassDaysForm(host: host)
            case .place(let p): PlaceForm(host: host, old: p)
            case .route(let p): RouteForm(host: host, from: p)
            case .base(let b): BaseForm(host: host, old: b)
            case .guests(let b): GuestsForm(host: host, base: b)
            case .arrange(let s): ArrangeForm(host: host, seat: s)
            case .items: EmptyView()
            }
        }
    }
}

/// 可以直接输入、也可以加减的整数。超出范围时由动作报错。
struct NumberRow: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        Stepper(value: $value, in: range) {
            HStack {
                Text(label)
                Spacer(minLength: 8)
                TextField(label, text: Binding(
                    get: { String(value) },
                    set: { input in
                        let digits = input.filter { $0.isNumber }.prefix(6)
                        value = min(range.upperBound, Int(digits) ?? 0)
                    }
                ))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 56)
                .accessibilityLabel(label)
            }
        }
    }
}

/// “本局详情”里的行程：时间、路线图、据点和休整。真人 KP 可以改，玩家只看和存取自己的物品。
struct JourneyTab: View {
    let table: GameTable
    let host: HostTable?
    /// 局面每次变化都会递增，靠它刷新
    let version: Int
    @Binding var sheet: JourneySheet?
    /// 推进或赶路的结果，或出错原因。这一页在弹出层里，全局提示会被挡住
    @State private var message = ""

    private var state: GameState { table.view.state }
    private var canEdit: Bool { host != nil && table.isKp }
    private var empty: Bool { state.hours == 0 && state.places.isEmpty && state.bases.isEmpty && state.projects.isEmpty }

    var body: some View {
        if !message.isEmpty { Section { Text(message) } }
        if empty && !canEdit {
            Text("还没有需要赶路或等待的事。主持人推进时间、画出路线或你们有了落脚处之后，会显示在这里。")
                .font(.subheadline).foregroundColor(.secondary)
        } else {
            timeSection
            if !state.places.isEmpty || canEdit { placeSection }
            if !state.bases.isEmpty || canEdit { baseSection }
            if canEdit || state.projects.contains(where: { !$0.finished }) { restSection }
        }
    }

    private func act(_ name: String, _ args: [String: JsonValue], tell: Bool = false) {
        guard let host else { return }
        Task { @MainActor in
            do {
                let text = try await host.session.act(name: name, args: args)
                message = tell ? text : ""
            } catch { message = (error as? CocError)?.message ?? error.localizedDescription }
        }
    }

    // MARK: 时间

    private var timeSection: some View {
        Section("时间") {
            Text(Journey.clock(state.hours)).font(.title3.weight(.semibold))
            if canEdit {
                HStack {
                    Button("1 小时") { pass(1) }.accessibilityLabel("过 1 小时")
                    Button("4 小时") { pass(4) }.accessibilityLabel("过 4 小时")
                    Button("1 天") { pass(24) }.accessibilityLabel("过 1 天")
                    Button("过几天") { sheet = .days }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func pass(_ hours: Int) { act("pass_time", ["hours": .number(Double(hours))], tell: true) }

    // MARK: 路线图

    private func placeName(_ id: String) -> String { state.places.first { $0.value.id == id }?.value.name ?? "" }

    private var placeSection: some View {
        Section {
            ForEach(state.places, id: \.value.id) { p in placeRow(p.value) }
            if canEdit {
                Button { sheet = .place(nil) } label: { Label("添加地点", systemImage: "plus") }
            }
        } header: {
            Text("路线图")
        } footer: {
            if state.places.isEmpty { Text("把故事会往来的地点和路程记在这里，赶路时自动算时间、掷遭遇。") }
        }
    }

    private func routeLine(_ r: RegionRoute, from id: String) -> String {
        let to = placeName(r.other(id) ?? "")
        return "→ \(to)　\(Journey.span(r.hours))，\(Journey.risk(r.risk))\(r.hidden ? "（玩家不知道）" : "")"
    }

    private func placeRow(_ p: RegionPlace) -> some View {
        let here = state.hereId == p.id
        let ways = state.routes.map(\.value).filter { $0.other(p.id) != nil }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(p.name).font(.headline)
                if here { Text("大家在这里").font(.caption).foregroundColor(.accentColor) }
                if p.hidden { Text("玩家不知道").font(.caption).foregroundColor(.orange) }
            }
            if !p.note.isEmpty { Text(p.note).font(.subheadline) }
            ForEach(ways) { r in
                Text(routeLine(r, from: p.id)).font(.caption).foregroundColor(.secondary)
            }
            if canEdit { placeButtons(p, here: here) }
        }
    }

    private func placeButtons(_ p: RegionPlace, here: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                if !here && state.hereId != nil {
                    Button("赶往这里") { act("travel", ["to": .string(p.id)], tell: true) }.accessibilityLabel("赶往\(p.name)")
                }
                if !here {
                    Button("已在这里") { act("region", ["action": .string("here"), "name": .string(p.id)]) }.accessibilityLabel("已在\(p.name)")
                }
                if state.places.count > 1 {
                    Button("加一条路") { sheet = .route(p) }.accessibilityLabel("从\(p.name)加一条路")
                }
                Button("修改") { sheet = .place(p) }.accessibilityLabel("修改\(p.name)")
                if !here {
                    Button { act("region", ["action": .string("remove"), "name": .string(p.id)]) } label: { Image(systemName: "trash") }
                        .accessibilityLabel("移除\(p.name)")
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: 据点

    private var me: Seat? { table.isSpectator ? nil : state.investigators.first { table.mine.contains($0.id) } }

    private var baseSection: some View {
        Section {
            ForEach(state.bases, id: \.value.id) { b in baseRow(b.value) }
            if canEdit && state.bases.count < 5 {
                Button { sheet = .base(nil) } label: { Label("新建据点", systemImage: "plus") }
            }
        } header: {
            Text("据点")
        } footer: {
            if state.bases.isEmpty { Text("有一处能回去的地方：存放物品，安置同伴，接待来客。") }
        }
    }

    private func baseRow(_ b: HomeBase) -> some View {
        let place = placeName(b.place)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(b.name).font(.headline)
                if !place.isEmpty { Text(place).font(.caption).foregroundColor(.secondary) }
            }
            if !b.note.isEmpty { Text(b.note).font(.subheadline) }
            if !b.people.isEmpty { Text("住在这里：\(b.people.joined(separator: "、"))").font(.caption).foregroundColor(.secondary) }
            Text(b.items.isEmpty ? "还没有存放东西" : "存放：\(Backpack.describe(b.items))").font(.caption).foregroundColor(.secondary)
            HStack {
                if let me { Button("存取物品") { sheet = .items(b, me) }.accessibilityLabel("在\(b.name)存取物品") }
                if canEdit {
                    Button("住客") { sheet = .guests(b) }.accessibilityLabel("\(b.name)的住客")
                    Button("修改") { sheet = .base(b) }.accessibilityLabel("修改\(b.name)")
                    Button { act("base", ["action": .string("remove"), "name": .string(b.id)]) } label: { Image(systemName: "trash") }
                        .accessibilityLabel("放弃\(b.name)")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: 休整

    private var restSection: some View {
        Section {
            if canEdit {
                ForEach(state.investigators) { s in arrangeRow(s) }
            }
            ForEach(state.projects.filter { !$0.finished }) { p in projectRow(p) }
        } header: {
            Text("休整")
        } footer: {
            if canEdit { Text("先让时间过去，再安排每个人这几天做什么。同一段时间只能用一次。") }
        }
    }

    private func arrangeRow(_ s: Seat) -> some View {
        let free = Journey.freeDays(state, s.id)
        return HStack {
            Text(s.displayName)
            Spacer(minLength: 0)
            Text("空闲 \(free) 天").font(.caption).foregroundColor(.secondary)
            Button("安排") { sheet = .arrange(s) }
                .disabled(free == 0)
                .accessibilityLabel("安排\(s.displayName)休整")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func projectRow(_ p: Project) -> some View {
        let owner = state.investigators.first { $0.character?.id == p.who }
        return HStack {
            Text("\(owner?.displayName ?? "")：\(p.name)　\(p.done)/\(p.need) 天").font(.subheadline)
            Spacer(minLength: 0)
            if canEdit, let owner {
                Button { act("downtime", ["character": .string(owner.id), "action": .string("drop"), "project": .string(p.id)]) } label: { Image(systemName: "trash") }
                    .accessibilityLabel("不再继续\(p.name)")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

// MARK: - 表单

private struct PassDaysForm: View {
    let host: HostTable
    @State private var days = 7

    var body: some View {
        DeskForm(title: "让时间过去", ok: "推进", submit: save) {
            Section {
                NumberRow(label: "几天", value: $days, range: 1...365)
            } footer: {
                Text("按天计的进度钟、期限和后果会跟着推进。之后可以给每个人安排这几天做什么。")
            }
        }
    }

    @MainActor
    private func save() async throws {
        try await host.session.act(name: "pass_time", args: ["days": .number(Double(days))])
    }
}

private struct PlaceForm: View {
    let host: HostTable
    let old: RegionPlace?
    @State private var name: String
    @State private var note: String
    @State private var hidden: Bool

    init(host: HostTable, old: RegionPlace?) {
        self.host = host
        self.old = old
        _name = State(initialValue: old?.name ?? "")
        _note = State(initialValue: old?.note ?? "")
        _hidden = State(initialValue: old?.hidden ?? false)
    }

    var body: some View {
        DeskForm(title: old.map { "修改\($0.name)" } ?? "添加地点", ok: "保存", submit: save) {
            Section {
                TextField("名字", text: $name).accessibilityLabel("地点名")
                TextField("说明（玩家可见）", text: $note, axis: .vertical).lineLimit(1...4).accessibilityLabel("地点说明")
                Toggle("玩家还不知道", isOn: $hidden)
            } footer: {
                if old?.hidden == true { Text("公开地点之后，通往这里的路要在“加一条路”里另外公开。") }
            }
        }
    }

    @MainActor
    private func save() async throws {
        try await host.session.act(name: "region", args: [
            "action": .string("place"), "id": .string(old?.id ?? ""), "name": .string(name), "note": .string(note), "hidden": .bool(hidden),
        ])
    }
}

private struct RouteForm: View {
    let host: HostTable
    let from: RegionPlace
    @State private var to = ""
    @State private var hours = 4
    @State private var risk = 0
    @State private var tableName = ""
    @State private var hidden = false

    private var others: [RegionPlace] { host.session.state.places.map(\.value).filter { $0.id != from.id } }

    var body: some View {
        DeskForm(title: "从\(from.name)出发的路", ok: "保存", submit: save) {
            Section {
                Picker("通往", selection: Binding(get: { to }, set: { pick($0) })) {
                    ForEach(others) { p in Text(p.name).tag(p.id) }
                }
                NumberRow(label: "要走几小时", value: $hours, range: 1...1440)
                Picker("风险", selection: $risk) {
                    ForEach(0..<4, id: \.self) { i in Text(Journey.risk(i)).tag(i) }
                }
                if !host.library.tables.isEmpty {
                    Picker("遭遇时抽哪张表", selection: $tableName) {
                        Text("内置的遭遇类型").tag("")
                        ForEach(host.library.tables) { t in Text(t.title).tag(t.title) }
                    }
                }
                Toggle("玩家还不知道", isOn: $hidden)
            } footer: {
                Text("每段路掷 1D6，点数不超过风险就有遭遇。通往玩家不知道的地点时，这条路总是不公开。")
            }
        }
        .onAppear {
            if to.isEmpty, let first = others.first { pick(first.id) }
        }
    }

    /// 已经有路时填上原来的内容。
    private func pick(_ id: String) {
        to = id
        guard let r = host.session.state.routes.first(where: { $0.value.joins(from.id, id) })?.value else {
            hidden = false
            return
        }
        hours = r.hours
        risk = r.risk
        hidden = r.hidden
        // 表可能已经从桌上拿走了
        tableName = host.library.tables.contains { $0.title == r.table } ? (r.table ?? "") : ""
    }

    @MainActor
    private func save() async throws {
        try await host.session.act(name: "region", args: [
            "action": .string("route"), "name": .string(from.id), "to": .string(to), "hours": .number(Double(hours)),
            "risk": .number(Double(risk)), "table": .string(tableName), "hidden": .bool(hidden),
        ])
    }
}

private struct BaseForm: View {
    let host: HostTable
    let old: HomeBase?
    @State private var name = ""
    @State private var note: String
    @State private var place: String

    init(host: HostTable, old: HomeBase?) {
        self.host = host
        self.old = old
        _note = State(initialValue: old?.note ?? "")
        _place = State(initialValue: old?.place ?? "")
    }

    private var places: [RegionPlace] { host.session.state.places.map(\.value) }

    var body: some View {
        DeskForm(title: old.map { "修改\($0.name)" } ?? "新建据点", ok: "保存", submit: save) {
            Section {
                if old == nil { TextField("名字，例如：旅店阁楼", text: $name).accessibilityLabel("据点名") }
                if !places.isEmpty {
                    Picker("在哪里", selection: $place) {
                        Text("不说明").tag("")
                        ForEach(places) { p in Text(p.name).tag(p.id) }
                    }
                }
                TextField("说明", text: $note, axis: .vertical).lineLimit(1...5).accessibilityLabel("据点说明")
            }
        }
        .onAppear {
            if old == nil && place.isEmpty { place = host.session.state.hereId ?? "" }
        }
    }

    @MainActor
    private func save() async throws {
        try await host.session.act(name: "base", args: [
            "action": .string("set"), "name": .string(old?.id ?? name), "note": .string(note), "place": .string(place),
        ])
    }
}

private struct GuestsForm: View {
    @Environment(\.dismiss) private var dismiss
    let host: HostTable
    let base: HomeBase
    @State private var who = ""
    @State private var failed = ""

    var body: some View {
        DeskForm(title: "\(base.name)的住客", ok: "住下", submit: save) {
            Section {
                TextField("同伴或来客的名字", text: $who).accessibilityLabel("住客名字")
            } header: {
                Text("谁来住下")
            } footer: {
                if !failed.isEmpty { Text(failed).foregroundColor(.red) }
            }
            if !base.people.isEmpty {
                Section("住在这里") {
                    ForEach(base.people, id: \.self) { p in
                        HStack {
                            Text(p)
                            Spacer(minLength: 0)
                            Button("离开") { leave(p) }.buttonStyle(.bordered).controlSize(.small).accessibilityLabel("\(p)离开")
                        }
                    }
                }
            }
        }
    }

    private func leave(_ p: String) {
        Task { @MainActor in
            do {
                _ = try await host.session.act(name: "base", args: ["action": .string("leave"), "name": .string(base.id), "who": .string(p)])
                dismiss()
            } catch { failed = (error as? CocError)?.message ?? error.localizedDescription }
        }
    }

    @MainActor
    private func save() async throws {
        try await host.session.act(name: "base", args: ["action": .string("guest"), "name": .string(base.id), "who": .string(who)])
    }
}

/// 在据点放下或取走自己的物品，一次动一种。
private struct BaseItemsView: View {
    @Environment(\.dismiss) private var dismiss
    let table: GameTable
    let base: HomeBase
    let seat: Seat
    @State private var failed = ""

    var body: some View {
        let mine = table.view.state.status[seat.id]?.held ?? []
        NavigationStack {
            List {
                if !failed.isEmpty { Section { Text(failed).foregroundColor(.red) } }
                Section("身上的") {
                    if mine.isEmpty { Text("没有东西").foregroundColor(.secondary) }
                    ForEach(mine) { x in row(x, "store", "放下") }
                }
                Section("存在这里的") {
                    if base.items.isEmpty { Text("没有东西").foregroundColor(.secondary) }
                    ForEach(base.items) { x in row(x, "take", "取走") }
                }
            }
            .navigationTitle("\(seat.displayName)在\(base.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func row(_ x: BagItem, _ action: String, _ label: String) -> some View {
        HStack {
            Text(Backpack.format(x))
            Spacer(minLength: 0)
            Button(label) { move(x, action) }.buttonStyle(.bordered).controlSize(.small).accessibilityLabel("\(label)\(x.name)")
        }
    }

    private func move(_ x: BagItem, _ action: String) {
        Task { @MainActor in
            do {
                try await table.baseItem(seatId: seat.id, BaseMsg(action: action, base: base.id, item: x.id.isEmpty ? x.name : x.id))
                dismiss()
            } catch { failed = (error as? CocError)?.message ?? error.localizedDescription }
        }
    }
}

private struct ArrangeForm: View {
    let host: HostTable
    let seat: Seat
    @State private var what = "rest"
    @State private var days = 1
    @State private var name = ""
    @State private var need = 30
    @State private var skill = ""

    private var free: Int { Journey.freeDays(host.session.state, seat.id) }
    private var mine: [Project] { host.session.state.projects.filter { $0.who == seat.character?.id && !$0.finished } }

    var body: some View {
        DeskForm(title: "安排\(seat.displayName)", ok: "确定", submit: save) {
            Section {
                Picker("这几天", selection: $what) {
                    Text("休养").tag("rest")
                    ForEach(mine) { p in Text("继续\(p.name)（\(p.done)/\(p.need) 天）").tag(p.id) }
                    Text("开始一件新的事").tag("new")
                }
                NumberRow(label: "用几天", value: $days, range: 1...max(1, free))
            } footer: {
                Text("空闲 \(free) 天")
            }
            if what == "new" { newSection }
        }
        .onAppear { days = max(1, free) }
    }

    private var newSection: some View {
        Section {
            TextField("例如：练习摄影、打听消息、修好怀表", text: $name).accessibilityLabel("休整做什么")
            NumberRow(label: "一共要几天", value: $need, range: 1...3650)
            if host.system == .coc7 {
                TextField("训练的技能（可以不填），例如：技艺:摄影", text: $skill).accessibilityLabel("训练的技能")
            }
        } header: {
            Text("做什么")
        } footer: {
            if host.system == .coc7 { Text("填了技能时，完成后结团可以做一次成长检定") }
        }
    }

    @MainActor
    private func save() async throws {
        var args: [String: JsonValue] = [
            "character": .string(seat.id), "days": .number(Double(days)), "action": .string(what == "rest" ? "rest" : "work"),
        ]
        if what == "new" {
            args["project"] = .string(name)
            args["need"] = .number(Double(need))
            args["skill"] = .string(skill)
        } else if what != "rest" {
            args["project"] = .string(what)
        }
        try await host.session.act(name: "downtime", args: args)
    }
}
