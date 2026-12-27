import SwiftUI
import D101Core

// MARK: - 记事

/// 正在新增或修改的一条记事。
struct MemoryEdit: Identifiable {
    let id = UUID()
    /// 以谁的身份：KP，或在场的本机玩家
    let who: String
    let old: Memory?
}

/// “本局详情”里的记事：已知的目标和传闻，以及共同回忆。只列看得到的，可以核对、修改和删除。
struct MemoryTab: View {
    let table: GameTable
    /// 局面每次变化都会递增，靠它刷新
    let version: Int
    @Binding var editing: MemoryEdit?
    let jump: (Int) -> Void
    /// 出错原因。这一页在弹出层里，全局提示会被挡住
    @State private var message = ""
    @State private var removing: Posted<Memory>?

    private var state: GameState { table.view.state }

    /// 以谁的身份核对；不能动时为空
    private func editor(_ p: Posted<Memory>) -> String? { table.isKp ? Seat.kp : table.mine.first { p.vis.canSee($0) } }
    private var me: String? { table.isKp ? Seat.kp : table.mine.first { state.seat($0)?.character != nil } }

    /// 共用屏幕时，只有一部分人知道的不直接显示。
    private var shown: [Posted<Memory>] {
        let all = state.memories.filter { p in !table.shared || table.mine.allSatisfy { p.vis.canSee($0) } }
        return all.filter { !$0.value.closed } + all.filter { $0.value.closed }
    }

    var body: some View {
        let list = shown
        let journal = list.filter { Memories.journal($0.value.kind) }
        let past = list.filter { !Memories.journal($0.value.kind) }
        let hidden = state.memories.count - list.count
        let attitudes = state.standings.map(\.value).filter { $0.shown }

        if !message.isEmpty { Section { Text(message).foregroundColor(.red) } }
        Section {
            if let me {
                Button { editing = MemoryEdit(who: me, old: nil) } label: { Label("记一条", systemImage: "plus") }
            }
        } footer: {
            Text("已经知道的目标、传闻，以及承诺、恩怨和大家都记得的笑话。只有在场的人知道，AI 同伴会据此说话。结团时可以存进战役。")
        }
        if !journal.isEmpty {
            Section("目标与传闻") { ForEach(journal, id: \.value.id) { p in row(p) } }
        }
        if !past.isEmpty {
            Section("共同回忆") { ForEach(past, id: \.value.id) { p in row(p) } }
        }
        if state.memories.isEmpty {
            Text("还没有值得记住的事。").font(.subheadline).foregroundColor(.secondary)
        }
        if !attitudes.isEmpty {
            Section("看得出的态度") { ForEach(attitudes) { x in Text(Ledger.line(x)).font(.subheadline) } }
        }
        if hidden > 0 {
            Text("另有 \(hidden) 条只有部分人知道，共用屏幕时不显示。").font(.caption).foregroundColor(.secondary)
        }
    }

    private func row(_ p: Posted<Memory>) -> some View {
        let m = p.value
        let source = m.eventId.flatMap { id in state.events.first { $0.id == id }?.seq }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(Memories.name(m.kind)).font(.caption.weight(.semibold)).foregroundColor(m.closed ? .secondary : .accentColor)
                if m.closed { Text("已了结").font(.caption).foregroundColor(.secondary) }
            }
            Text(m.text)
            if let due = m.due, !due.isEmpty {
                Text("期限：\(due)").font(.caption).foregroundColor(m.closed ? .secondary : .orange)
            }
            Text("在场：\(m.names.joined(separator: "、"))").font(.caption).foregroundColor(.secondary)
            if let who = editor(p) {
                HStack {
                    if let source { Button("看原文") { jump(source) } }
                    Button(m.closed ? "还没完" : "了结") { change(who, MemoryMsg(action: m.closed ? "reopen" : "close", id: m.id)) }
                    Button("修改") { editing = MemoryEdit(who: who, old: m) }
                    Button { removing = p } label: { Image(systemName: "trash") }.accessibilityLabel("删掉回忆：\(m.text)")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .alert("删掉这条回忆？", isPresented: Binding(get: { removing?.value.id == m.id }, set: { if !$0 { removing = nil } })) {
            Button("删掉", role: .destructive) {
                if let who = editor(p) { change(who, MemoryMsg(action: "remove", id: m.id)) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("之后谁都不会再提起它，存进战役的也会一并去掉。")
        }
    }

    private func change(_ who: String, _ m: MemoryMsg) {
        Task { @MainActor in
            do {
                try await table.memory(seatId: who, m)
                message = ""
            } catch { message = (error as? CocError)?.message ?? error.localizedDescription }
        }
    }
}

/// 新增或修改一条记事。
@MainActor
struct MemoryForm: View {
    let table: GameTable
    let edit: MemoryEdit
    @State private var kind: MemoryKind
    @State private var text: String
    @State private var due: String
    /// 从现在起几天之内；0 为不计时
    @State private var days = 0
    @State private var present: Set<String>

    init(table: GameTable, edit: MemoryEdit) {
        self.table = table
        self.edit = edit
        let s = table.view.state
        let people = s.investigators
        let anchor = edit.who == Seat.kp ? (people.first?.id ?? "") : edit.who
        let here = people.filter { p in
            if let old = edit.old { return p.character.map { old.who.contains($0.id) } ?? false }
            return s.together(anchor, p.id)
        }
        _kind = State(initialValue: edit.old?.kind ?? .promise)
        _text = State(initialValue: edit.old?.text ?? "")
        _due = State(initialValue: edit.old?.due ?? "")
        _present = State(initialValue: Set(here.map(\.id)))
    }

    private var people: [Seat] { table.view.state.investigators }

    var body: some View {
        DeskForm(title: edit.old == nil ? "记一条回忆" : "修改回忆", ok: "保存", submit: save) {
            Section {
                Picker("类型", selection: $kind) {
                    ForEach(MemoryKind.allCases, id: \.self) { k in Text(Memories.name(k)).tag(k) }
                }
                TextField("例如：答应沈医生替他保密", text: $text, axis: .vertical).lineLimit(1...5).accessibilityLabel("回忆内容")
                TextField("期限（可以不填）", text: $due)
                NumberRow(label: "或者几天之内", value: $days, range: 0...3650)
            } footer: {
                Text("期限用故事里的时间写，例如：周五天亮前。填了几天之内时从现在算起，过期后会提醒主持人；0 为不计时。")
            }
            Section("当时谁在场") {
                ForEach(people) { p in
                    Toggle(p.displayName, isOn: Binding(get: { present.contains(p.id) }, set: { on in
                        if on { present.insert(p.id) } else { present.remove(p.id) }
                    }))
                }
            }
        }
    }

    private func save() async throws {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 加入者的错误要等房主回复才知道，能在本机查的先查
        if t.isEmpty { throw CocError("请写下要记住什么") }
        if t.count > Memories.maxText { throw CocError("最多 \(Memories.maxText) 字") }
        var until = due.trimmingCharacters(in: .whitespacesAndNewlines)
        // 原来的期限是按天数写的，重新计时后要跟着换
        if days > 0, let at = edit.old?.dueAt, until == "第 \(Journey.day(at)) 天" { until = "" }
        let msg = MemoryMsg(
            action: edit.old == nil ? "add" : "edit", id: edit.old?.id, kind: kind, text: t,
            present: people.map(\.id).filter { present.contains($0) }, due: until,
            dueDays: days > 0 ? days : nil
        )
        try await table.memory(seatId: edit.who, msg)
    }
}

// MARK: - 聊聊

/// 找 AI 同伴聊天。
struct TalkTarget: Identifiable {
    let me: Seat
    let mate: Seat
    var id: String { "\(me.id)>\(mate.id)" }
}

struct TalkForm: View {
    let target: TalkTarget
    /// 页面收起后再说出口，回答在对话里慢慢出来
    let send: (String) -> Void
    @State private var text = ""

    var body: some View {
        DeskForm(title: "和\(target.mate.displayName)聊聊", ok: "说出口", submit: submit) {
            Section {
                TextField("\(target.me.displayName)想说什么？", text: $text, axis: .vertical).lineLimit(3...8).accessibilityLabel("想说的话")
            } footer: {
                Text("趁现在没事说说话。对方会按自己的性格回答，不会推进剧情。身边的人都听得到；想私下说，请用“递纸条”。")
            }
        }
    }

    @MainActor
    private func submit() async throws {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { throw CocError("先写下想说的话") }
        if t.count > 2000 { throw CocError("最多 2000 字") }
        send(t)
    }
}

// MARK: - 幕后

private enum BackstageSheet: Identifiable {
    case consequence(Consequence?)
    case standing(Standing?)

    var id: String {
        switch self {
        case .consequence(let c): return "c:\(c?.id ?? "")"
        case .standing(let s): return "s:\(s?.id ?? "")"
        }
    }
}

/// 幕后：后果与口碑。玩家打开前要先提示剧透，由调用处负责。
struct BackstageView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var host: HostTable
    @State private var sheet: BackstageSheet?
    @State private var message = ""

    private var consequences: [Consequence] {
        let s = host.session.state
        let all = s.consequences.map(\.value)
        let open = all.filter { !$0.done }
        return open.filter { Ledger.due(s, $0) } + open.filter { !Ledger.due(s, $0) } + all.filter { $0.done }
    }

    var body: some View {
        NavigationStack {
            List {
                if !message.isEmpty { Section { Text(message).foregroundColor(.red) } }
                Section {
                    ForEach(consequences) { c in consequenceRow(c) }
                    Button { sheet = .consequence(nil) } label: { Label("添加", systemImage: "plus") }.accessibilityLabel("添加后果")
                } header: {
                    Text("后果")
                } footer: {
                    if host.session.state.consequences.isEmpty { Text("还没有记下什么后果。") }
                }
                Section {
                    ForEach(host.session.state.standings, id: \.value.id) { p in standingRow(p.value) }
                    Button { sheet = .standing(nil) } label: { Label("改变态度", systemImage: "plus") }
                } header: {
                    Text("各方态度")
                } footer: {
                    Text("只有 KP 知道。AI 主持会自己记，你可以改正。")
                }
            }
            .navigationTitle("幕后")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .sheet(item: $sheet) { s in
                switch s {
                case .consequence(let old): ConsequenceForm(host: host, old: old)
                case .standing(let old): StandingForm(host: host, old: old)
                }
            }
        }
    }

    private func consequenceRow(_ c: Consequence) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if Ledger.due(host.session.state, c) {
                Text("可以兑现了").font(.caption.weight(.semibold)).foregroundColor(.orange)
            } else if c.done {
                Text("已兑现").font(.caption).foregroundColor(.secondary)
            }
            Text(Ledger.line(c)).font(.subheadline)
            HStack {
                if !c.done { Button("已兑现") { act("consequence", ["action": .string("done"), "id": .string(c.id)]) } }
                Button("修改") { sheet = .consequence(c) }
                Button { act("consequence", ["action": .string("cancel"), "id": .string(c.id)]) } label: { Image(systemName: "trash") }
                    .accessibilityLabel("取消后果：\(c.effect)")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func standingRow(_ x: Standing) -> some View {
        HStack {
            Text("\(Ledger.line(x))\(x.shown ? "" : "（玩家不知道）")").font(.subheadline)
            Spacer(minLength: 0)
            Button("改变") { sheet = .standing(x) }.accessibilityLabel("改变\(x.name)的态度")
            Button { act("standing", ["who": .string(x.id), "remove": .bool(true)]) } label: { Image(systemName: "trash") }
                .accessibilityLabel("删掉\(x.name)的口碑")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func act(_ name: String, _ args: [String: JsonValue]) {
        Task { @MainActor in
            do {
                try await host.session.act(name: name, args: args)
                message = ""
            } catch { message = (error as? CocError)?.message ?? error.localizedDescription }
        }
    }
}

private struct ConsequenceForm: View {
    let host: HostTable
    let old: Consequence?
    @State private var cause: String
    @State private var effect: String
    @State private var knows: String
    @State private var when: ConsequenceWhen
    @State private var at: String
    @State private var after = 0

    init(host: HostTable, old: Consequence?) {
        self.host = host
        self.old = old
        _cause = State(initialValue: old?.cause ?? "")
        _effect = State(initialValue: old?.effect ?? "")
        _knows = State(initialValue: old?.knows ?? "")
        _when = State(initialValue: old?.when ?? .later)
        _at = State(initialValue: old?.at ?? "")
    }

    var body: some View {
        DeskForm(title: old == nil ? "添加后果" : "修改后果", ok: "保存", submit: save) {
            Section("玩家做了什么") {
                TextField("例如：烧掉账本", text: $cause, axis: .vertical).lineLimit(1...4).accessibilityLabel("玩家做了什么")
            }
            Section("之后会怎样") {
                TextField("例如：沈医生拒绝再给你们看诊", text: $effect, axis: .vertical).lineLimit(1...5).accessibilityLabel("之后会怎样")
            }
            Section {
                TextField("谁知道这件事", text: $knows)
                Picker("什么时候", selection: $when) {
                    Text("合适的时候").tag(ConsequenceWhen.later)
                    Text("到某个地点时").tag(ConsequenceWhen.scene)
                    Text("下一局").tag(ConsequenceWhen.nextGame)
                    Text("过几天").tag(ConsequenceWhen.day)
                }
                if when == .scene { TextField("地点", text: $at).accessibilityLabel("兑现地点") }
                if when == .day {
                    if let day = old?.day { Text("现在定在第 \(day) 天，填 0 不变").font(.caption).foregroundColor(.secondary) }
                    NumberRow(label: "从现在起过几天", value: $after, range: 0...3650)
                }
            } footer: {
                Text("不知道的人不会有反应")
            }
        }
    }

    @MainActor
    private func save() async throws {
        let moment: String
        switch when {
        case .later: moment = "later"
        case .scene: moment = "scene"
        case .nextGame: moment = "next_game"
        case .day: moment = "day"
        }
        var args: [String: JsonValue] = [
            "action": .string(old == nil ? "add" : "edit"), "cause": .string(cause), "effect": .string(effect),
            "knows": .string(knows), "when": .string(moment), "at": .string(at),
        ]
        if let old { args["id"] = .string(old.id) }
        if when == .day && after > 0 { args["after_days"] = .number(Double(after)) }
        if when == .day && after == 0 && old?.day == nil { throw CocError("请写明从现在起过几天") }
        try await host.session.act(name: "consequence", args: args)
    }
}

private struct StandingForm: View {
    let host: HostTable
    let old: Standing?
    @State private var who = ""
    @State private var place: String
    @State private var change = 1
    @State private var reason = ""
    @State private var heard = ""
    @State private var shown: Bool

    init(host: HostTable, old: Standing?) {
        self.host = host
        self.old = old
        _place = State(initialValue: old?.place ?? "")
        _shown = State(initialValue: old?.shown ?? false)
    }

    var body: some View {
        DeskForm(title: old.map { "\($0.name)的态度" } ?? "改变态度", ok: "保存", submit: save) {
            if old == nil {
                Section {
                    TextField("人物或势力", text: $who)
                    TextField("地点", text: $place).accessibilityLabel("所在地点")
                } footer: {
                    Text("同名势力在各地分别计算")
                }
            }
            Section {
                Picker("变化", selection: $change) {
                    Text("好了很多").tag(2)
                    Text("好一些").tag(1)
                    Text("差一些").tag(-1)
                    Text("差了很多").tag(-2)
                }
                TextField("因为什么", text: $reason)
                TextField("对方怎么知道的，例如：亲眼看见、听护工说起", text: $heard, axis: .vertical).lineLimit(1...3)
                if old?.shown != true { Toggle("玩家看得出来（原因也会显示）", isOn: $shown) }
            }
        }
    }

    @MainActor
    private func save() async throws {
        try await host.session.act(name: "standing", args: [
            "who": .string(old?.id ?? who), "place": .string(place), "change": .number(Double(change)),
            "reason": .string(reason), "heard": .string(heard), "shown": .bool(shown),
        ])
    }
}
