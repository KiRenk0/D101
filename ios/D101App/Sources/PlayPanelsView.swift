import SwiftUI
import D101Core

struct PlayPanelsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let table: GameTable
    let hostTable: HostTable?

    @State private var tab = 0
    @State private var noteText = ""
    @State private var summaryText = ""
    @State private var summaryRevealed = false
    @State private var shareFile: ShareFile?
    @State private var diceExpr = "1D100"
    @State private var newSeatName = ""

    private var state: GameState { table.view.state }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("角色").tag(0)
                    Text("线索").tag(1)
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
                    if !st.items.isEmpty {
                        Text("携带：\(st.items.joined(separator: "、"))").font(.caption).foregroundColor(.secondary)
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

    @ViewBuilder
    private var cluesTab: some View {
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
                ForEach(state.clueList, id: \.clueId) { cl in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(cl.title).font(.headline)
                        Text(cl.text).font(.subheadline)
                    }
                }
            }
        }
        let world = WorldDirectory.build(visibleState: state, notes: table.worldNotes)
        if !world.isEmpty {
            Section("人物与地点") {
                ForEach(world) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(item.name).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(item.kind == "npc" ? "人物" : "地点").font(.caption2).foregroundColor(.secondary)
                        }
                        if !item.summary.isEmpty { Text(item.summary).font(.caption).foregroundColor(.secondary) }
                        if !item.note.isEmpty { Text("备注：\(item.note)").font(.caption) }
                    }
                }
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

            Section("座位与重来") {
                ForEach(state.seats, id: \.id) { s in
                    HStack {
                        Text(s.id == Seat.kp ? "KP（主持人）" : s.displayName)
                        Spacer()
                        Text(s.control == .ai ? "AI" : (s.control == .local ? "真人" : "联机"))
                            .font(.caption).foregroundColor(.secondary)
                    }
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

struct KpToolsView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let table: HostTable

    @State private var assistantQuestion = ""
    @State private var clueTitle = ""
    @State private var clueText = ""
    @State private var sceneTitle = ""
    @State private var sceneDesc = ""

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
            }
            .navigationTitle("主持工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }
}

struct SettleView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let table: GameTable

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
            }
            .navigationTitle("结团结算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}
