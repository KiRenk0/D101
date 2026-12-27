import SwiftUI
import D101Core

/// 放置或修改一件能动手的东西。
struct PropForm: View {
    let host: HostTable
    /// 地图上已有的
    let token: MapToken?
    /// 场景里记下的
    let old: Posted<SceneProp>?
    let onMap: Bool
    @State private var name = ""
    @State private var state: String
    @State private var at: String
    @State private var block: PropBlock
    @State private var light: Int
    @State private var hidden: Bool

    init(host: HostTable, token: MapToken? = nil, old: Posted<SceneProp>? = nil, onMap: Bool) {
        self.host = host
        self.token = token
        self.old = old
        self.onMap = onMap
        _state = State(initialValue: token?.prop?.state ?? old?.value.state ?? "")
        _at = State(initialValue: token?.at.description ?? "")
        _block = State(initialValue: token?.prop?.block ?? .clear)
        _light = State(initialValue: token?.light ?? 0)
        _hidden = State(initialValue: token?.hidden ?? old.map { $0.vis == .kp } ?? false)
    }

    private var known: String? { token?.name ?? old?.value.name }

    var body: some View {
        DeskForm(title: known ?? "放置物件", ok: "保存", submit: save) {
            Section {
                if known == nil {
                    TextField("是什么，例如：推车、配电箱、油灯", text: $name).accessibilityLabel("物件名")
                }
                TextField("现在的样子，例如：翻倒、拉下、点着", text: $state).accessibilityLabel("物件状态")
            } footer: {
                Text("现在的样子玩家可见")
            }
            if onMap {
                Section {
                    TextField("格子，例如 C5", text: $at).autocorrectionDisabled().accessibilityLabel("物件格子")
                    Picker("挡不挡", selection: $block) {
                        Text("不挡").tag(PropBlock.clear)
                        Text("挡路").tag(PropBlock.move)
                        Text("挡路也挡视线").tag(PropBlock.sight)
                    }
                    Stepper("照亮 \(light) 格", value: $light, in: 0...60)
                }
            }
            Section { Toggle("玩家还没发现", isOn: $hidden) }
        }
    }

    @MainActor
    private func save() async throws {
        var args: [String: JsonValue] = [
            "name": .string(token?.id ?? old?.value.id ?? name), "state": .string(state), "hidden": .bool(hidden),
        ]
        if onMap {
            args["at"] = .string(at)
            args["blocks"] = .string(block.rawValue)
            args["light"] = .number(Double(light))
        }
        try await host.session.act(name: "prop", args: args)
    }
}

/// 记下一次配合，加成用在接下来的一次检定上。
struct AssistForm: View {
    let host: HostTable
    let onSent: () -> Void
    @State private var helper = ""
    @State private var target = ""
    @State private var kind = BoostKind.help
    @State private var how = ""

    private var people: [Seat] { host.session.state.investigators }

    var body: some View {
        DeskForm(title: "配合", ok: "记下配合", submit: send) {
            Section {
                Picker("谁出手", selection: $helper) {
                    ForEach(people) { s in Text(s.displayName).tag(s.id) }
                }
                Picker("帮谁", selection: $target) {
                    ForEach(people) { s in Text(s.displayName).tag(s.id) }
                }
                Picker("方式", selection: $kind) {
                    ForEach(BoostKind.allCases, id: \.self) { k in Text(BoostBody.name(k)).tag(k) }
                }
                TextField("怎么帮", text: $how, axis: .vertical).lineLimit(1...3)
            } footer: {
                Text(BoostBody.effect(host.system, kind))
            }
        }
        .onAppear {
            if helper.isEmpty { helper = people.first?.id ?? "" }
            if target.isEmpty { target = people.dropFirst().first?.id ?? "" }
        }
    }

    @MainActor
    private func send() async throws {
        try await host.session.act(name: "assist", args: [
            "helper": .string(helper), "target": .string(target), "kind": .string(kind.rawValue), "how": .string(how),
        ])
        onSent()
    }
}

/// 不打也能过：结束战斗时说明是怎样结束的。
enum CombatEnd {
    static let all: [(id: String, label: String)] = [
        ("won", "打赢了"), ("fled", "撤离"), ("talked", "谈成了"), ("evaded", "躲过去了"), ("captured", "制服了对方"), ("", "不说明"),
    ]
}
