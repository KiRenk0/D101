import SwiftUI
import D101Core

/// 主持人先说明目的、检定和代价，由玩家决定。
struct RulingCard: View {
    let ruling: RulingBody
    /// 打算这样做的人
    let name: String
    /// 还在等决定
    let pending: Bool
    /// 由本机的座位决定
    let mine: Bool
    let busy: Bool
    let canAskHelp: Bool
    let highlighted: Bool
    let accent: Color
    let onDo: () -> Void
    let onHelp: () -> Void
    let onDrop: () -> Void
    /// 已经决定的裁定可以记成桌规，只有房主能用
    let onKeep: (() -> Void)?

    private var border: Color { highlighted ? Color.orange : (pending ? accent : Color.secondary.opacity(0.3)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(name)的打算　\(ruling.goal)").font(.subheadline.weight(.semibold))
            if ruling.check.isEmpty {
                Text("不用掷骰").font(.subheadline).foregroundColor(.secondary)
            } else {
                Text("检定：\(ruling.check)").font(.subheadline)
            }
            if !ruling.risk.isEmpty { Text("可能的代价：\(ruling.risk)").font(.subheadline) }
            if pending && mine {
                HStack(spacing: 8) {
                    Button("照做", action: onDo).buttonStyle(.borderedProminent)
                    if canAskHelp { Button("找人帮忙", action: onHelp).buttonStyle(.bordered) }
                    Button("不做了", action: onDrop).buttonStyle(.bordered)
                }
                .controlSize(.small)
                .disabled(busy)
                Text("也可以在下面写别的行动，直接改主意。").font(.caption).foregroundColor(.secondary)
            } else if pending {
                Text("等待\(name)决定").font(.caption).foregroundColor(.secondary)
            } else if let onKeep {
                Button("记成桌规", action: onKeep).buttonStyle(.bordered).controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(border, lineWidth: pending && mine ? 2 : 1))
    }
}

/// 选一个人帮忙。
struct HelperSheet: View {
    @Environment(\.dismiss) private var dismiss
    let others: [Seat]
    let pick: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(others) { seat in
                        Button(seat.displayName) {
                            pick(seat.id)
                            dismiss()
                        }
                    }
                } footer: {
                    Text("主持人会按规则决定能不能帮上忙，再重新说明。")
                }
            }
            .navigationTitle("请谁帮忙？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 从裁定卡片带到桌规页的草稿。
struct HouseRuleDraft: Identifiable {
    let id = UUID()
    let text: String
}

/// 新增或修改一条桌规。
struct HouseRuleForm: View {
    let host: HostTable
    let old: HouseRuleBody?
    @State private var text: String

    init(host: HostTable, old: HouseRuleBody?, text: String = "") {
        self.host = host
        self.old = old
        _text = State(initialValue: old?.text ?? text)
    }

    var body: some View {
        DeskForm(title: old == nil ? "记成桌规" : "修改桌规", ok: "保存", submit: save) {
            Section {
                TextField("例如：推车里只能藏一个人", text: $text, axis: .vertical)
                    .lineLimit(2...6)
                    .accessibilityLabel("桌规内容")
            } footer: {
                Text("以后遇到同类情况都照这条处理，AI 主持也会遵守。所有人都能看到，不要写进秘密。")
            }
        }
    }

    @MainActor
    private func save() async throws {
        try await host.session.act(name: "house_rule", args: ["id": .string(old?.ruleId ?? ""), "text": .string(text)])
    }
}

/// 真人 KP 的裁定表单：先把打算和代价说给玩家听，照做时才掷骰。
@MainActor
struct RulingForm: View {
    let host: HostTable
    let onSent: () -> Void

    @State private var who = ""
    @State private var goal = ""
    @State private var skill = ""
    @State private var difficulty = "regular"
    @State private var bonus = 0
    /// DC、DV 或自定义规则的目标值
    @State private var target: String
    @State private var advantage = 0
    @State private var modifier = ""
    @State private var luck = ""
    @State private var dice: String
    @State private var low: Bool
    @State private var hidden = false
    @State private var risk = ""
    @State private var fail = ""

    init(host: HostTable, onSent: @escaping () -> Void) {
        self.host = host
        self.onSent = onSent
        let sheet = host.library.check
        let first: String
        switch host.system {
        case .coc7: first = ""
        case .dnd5e: first = "15"
        case .cpred: first = "13"
        case .custom: first = sheet?.target.map { String($0) } ?? "15"
        }
        _target = State(initialValue: first)
        _dice = State(initialValue: sheet?.dice ?? "1D20")
        _low = State(initialValue: sheet?.low ?? false)
    }

    /// AI 队友不用征求同意
    private var people: [Seat] { host.session.state.investigators.filter { $0.control != .ai } }

    var body: some View {
        DeskForm(title: "裁定", ok: "说给玩家听", submit: send) {
            Section {
                Picker(host.system == .coc7 ? "调查员" : "角色", selection: $who) {
                    ForEach(people) { s in Text(s.displayName).tag(s.id) }
                }
                TextField("玩家想做什么", text: $goal, axis: .vertical).lineLimit(1...4)
            }
            Section {
                TextField(host.system == .dnd5e ? "技能、属性或豁免" : "技能或属性", text: $skill)
                if !skill.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    rollFields
                    Toggle("暗骰，只有我知道结果", isOn: $hidden)
                }
            } header: {
                Text("检定")
            } footer: {
                Text("留空表示不用掷骰")
            }
            Section("代价") {
                TextField("能预见的代价（玩家可见）", text: $risk, axis: .vertical).lineLimit(1...4)
                TextField("失败的后果（只有你看到）", text: $fail, axis: .vertical).lineLimit(1...4)
            }
        }
        .onAppear {
            if who.isEmpty { who = people.first?.id ?? "" }
        }
    }

    @ViewBuilder
    private var rollFields: some View {
        switch host.system {
        case .coc7:
            Picker("难度", selection: $difficulty) {
                Text("普通").tag("regular")
                Text("困难").tag("hard")
                Text("极难").tag("extreme")
            }
            Picker("奖惩骰", selection: $bonus) {
                Text("无").tag(0)
                Text("奖励 1").tag(1)
                Text("奖励 2").tag(2)
                Text("惩罚 1").tag(-1)
                Text("惩罚 2").tag(-2)
            }
        case .dnd5e:
            numberRow("难度 DC", $target)
            Picker("优势", selection: $advantage) {
                Text("普通").tag(0)
                Text("优势").tag(1)
                Text("劣势").tag(-1)
            }
            numberRow("临时调整", $modifier)
        case .cpred:
            numberRow("难度 DV", $target)
            numberRow("临时调整", $modifier)
            numberRow("花费幸运", $luck)
        case .custom:
            TextField("检定骰", text: $dice)
            Picker("成功条件", selection: $low) {
                Text("总值不低于目标").tag(false)
                Text("骰子不高于数值").tag(true)
            }
            if !low { numberRow("目标值", $target) }
            numberRow("临时调整", $modifier)
        }
    }

    private func numberRow(_ label: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField("0", text: value)
                .keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
                .accessibilityLabel(label)
        }
    }

    private func arguments() -> [String: JsonValue] {
        let coc = host.system == .coc7
        var args: [String: JsonValue] = [
            coc ? "investigator" : "character": .string(who),
            "goal": .string(goal), "risk": .string(risk), "fail": .string(fail),
        ]
        let name = skill.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return args }
        args[coc ? "skill" : "name"] = .string(name)
        args["hidden"] = .bool(hidden)
        func put(_ key: String, _ text: String) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { args[key] = .string(t) }
        }
        switch host.system {
        case .coc7:
            args["difficulty"] = .string(difficulty)
            args["bonus"] = .number(Double(bonus))
        case .dnd5e:
            put("dc", target)
            args["advantage"] = .number(Double(advantage))
            put("modifier", modifier)
        case .cpred:
            put("dv", target)
            put("modifier", modifier)
            put("luck", luck)
        case .custom:
            put("dice", dice)
            args["compare"] = .string(low ? "at_most" : "at_least")
            if !low { put("target", target) }
            put("modifier", modifier)
        }
        return args
    }

    @MainActor
    private func send() async throws {
        try await host.session.act(name: "offer_ruling", args: arguments())
        onSent()
    }
}
