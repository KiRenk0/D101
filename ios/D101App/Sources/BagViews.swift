import SwiftUI
import D101Core

/// 背包的数据与权限。跑团时来自 GameTable，角色卡页直接改卡。
struct BagSource {
    let card: D101Core.Character
    let status: Status?
    let items: [BagItem]
    /// 全队公共物品；角色卡页没有
    let stash: [BagItem]?
    /// 可以转交的队友
    let mates: [Seat]
    /// 能否整理这个背包
    let canAct: Bool
    /// 能否凭空增加物品、改名称和数量
    let canEdit: Bool
    let act: @MainActor (ItemMsg) async throws -> Void
}

enum BagSheet: Identifiable {
    case item(BagItem)
    case stash(BagItem)
    case add

    var id: String {
        switch self {
        case .item(let x): return "item:\(x.id)"
        case .stash(let x): return "stash:\(x.id)"
        case .add: return "add"
        }
    }
}

private let bagKinds: [(kind: BagKind, label: String)] = [
    (.weapon, "武器"), (.armor, "护甲"), (.consumable, "消耗品"), (.tool, "工具"), (.document, "文件"), (.valuable, "贵重物"), (.other, "其他"),
]

private func bagLabel(_ k: BagKind) -> String { bagKinds.first(where: { $0.kind == k })?.label ?? "" }

private func bagMeta(_ system: RuleSystem, _ x: BagItem, inner: Int) -> String {
    let w = Backpack.weightOf(system, x) * Double(x.count)
    let kind = Backpack.kindOf(system, x)
    var parts: [String] = []
    if x.equipped { parts.append("装备中") }
    if kind != .other { parts.append(bagLabel(kind)) }
    if w > 0 { parts.append("\(Backpack.number(w)) \(Backpack.unit(system))") }
    if x.container { parts.append(inner > 0 ? "内有 \(inner) 种" : "空容器") }
    return parts.joined(separator: " · ")
}

private struct BagRow: View {
    let system: RuleSystem
    let item: BagItem
    let inner: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Backpack.format(item)).fontWeight(item.equipped ? .semibold : .regular).foregroundColor(.primary)
            let meta = bagMeta(system, item, inner: inner)
            if !meta.isEmpty { Text(meta).font(.caption).foregroundColor(.secondary) }
            if let note = item.note { Text(note).font(.caption).foregroundColor(.secondary) }
        }
    }
}

/// 背包内容，放在 List 里使用：负重、分类、容器、武器、现金与公共物品。
struct BagSections: View {
    let source: BagSource
    let open: (BagSheet) -> Void

    @State private var kind: BagKind?
    @State private var query = ""
    @State private var folded: Set<String> = []

    private var system: RuleSystem { source.card.system }
    private var word: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var present: [BagKind] {
        let all = Set(source.items.map { Backpack.kindOf(system, $0) })
        return bagKinds.map(\.kind).filter { all.contains($0) }
    }
    /// 选中的分类已经没有物品时，回到“全部”
    private var picked: BagKind? { kind.flatMap { present.contains($0) ? $0 : nil } }

    private func matches(_ x: BagItem) -> Bool {
        if let k = picked, Backpack.kindOf(system, x) != k { return false }
        return word.isEmpty || x.name.contains(word) || (x.note ?? "").contains(word)
    }

    private func inner(_ x: BagItem) -> [BagItem] { x.container ? source.items.filter { $0.inside == x.id } : [] }
    private var shown: [BagItem] { source.items.filter { x in x.inside == nil && (matches(x) || inner(x).contains(where: matches)) } }

    var body: some View {
        Section {
            loadView
            if present.count > 1 {
                Picker("分类", selection: $kind) {
                    Text("全部").tag(BagKind?.none)
                    ForEach(present, id: \.self) { k in Text(bagLabel(k)).tag(Optional(k)) }
                }
            }
            if source.items.count > 6 || !query.isEmpty { TextField("查找物品", text: $query) }
            ForEach(shown) { x in
                itemRow(x)
                if !folded.contains(x.id) || !word.isEmpty {
                    ForEach(inner(x).filter(matches)) { y in itemRow(y).padding(.leading, 24) }
                }
            }
            if shown.isEmpty {
                Text(source.items.isEmpty ? "背包是空的。" : "没有符合条件的物品。").font(.subheadline).foregroundColor(.secondary)
            }
            if source.canEdit {
                Button { open(.add) } label: { Label("添加物品", systemImage: "plus") }
            }
        } header: {
            Text("物品")
        }
        if !source.card.weapons.isEmpty { weaponSection }
        if !source.card.cash.isEmpty {
            Section("现金与资产") { Text(source.card.cash) }
        }
        if let stash = source.stash { stashSection(stash) }
    }

    @ViewBuilder
    private var loadView: some View {
        let load = Backpack.load(source.card, source.items)
        if load.weight > 0 || load.limit != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let limit = load.limit {
                    Text("负重 \(Backpack.number(load.weight)) / \(Backpack.number(limit)) \(load.unit)").font(.caption)
                    ProgressView(value: min(load.weight, max(limit, 0.01)), total: max(limit, 0.01)).tint(load.over ? Color.red : Color.accentColor)
                } else {
                    Text("负重 \(Backpack.number(load.weight)) \(load.unit)（没有设置上限）").font(.caption).foregroundColor(.secondary)
                }
                if load.over {
                    Text("已经超重。程序不会自动改变数值，由主持人决定影响。").font(.caption).foregroundColor(.red)
                }
            }
        }
    }

    @ViewBuilder
    private func itemRow(_ x: BagItem) -> some View {
        let inside = inner(x)
        HStack {
            if source.canAct {
                Button { open(.item(x)) } label: {
                    BagRow(system: system, item: x, inner: inside.count).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                BagRow(system: system, item: x, inner: inside.count)
            }
            if !inside.isEmpty {
                Button {
                    if folded.contains(x.id) { folded.remove(x.id) } else { folded.insert(x.id) }
                } label: {
                    Image(systemName: folded.contains(x.id) ? "chevron.right" : "chevron.down")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(folded.contains(x.id) ? "展开\(x.name)" : "折叠\(x.name)")
            }
        }
    }

    private func weaponText(_ w: Weapon) -> String {
        guard system == .coc7 else { return [w.skill, w.damage, w.range].filter { !$0.isEmpty }.joined(separator: " · ") }
        let max = Rules.parseWeaponInt(w.ammo)
        let ammo = max > 0 ? "弹药 \(source.status?.ammo?[w.name] ?? max)/\(max)" : ""
        return [w.skill, w.damage, w.range, ammo].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var weaponSection: some View {
        Section("武器与弹药") {
            ForEach(Array(source.card.weapons.enumerated()), id: \.offset) { _, w in
                VStack(alignment: .leading, spacing: 2) {
                    Text(w.name)
                    Text(weaponText(w)).font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }

    private func stashSection(_ stash: [BagItem]) -> some View {
        Section("全队公共物品") {
            if stash.isEmpty {
                Text("还没有公共物品。点开自己的物品，可以放进来给大家用。").font(.subheadline).foregroundColor(.secondary)
            }
            ForEach(stash.filter { $0.inside == nil }) { x in
                let inside = stash.filter { $0.inside == x.id }
                Button { open(.stash(x)) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        BagRow(system: system, item: x, inner: inside.count)
                        if !inside.isEmpty { Text(Backpack.names(inside)).font(.caption).foregroundColor(.secondary) }
                    }
                }
                .disabled(!source.canAct)
            }
        }
    }
}

/// 物品详情、公共物品和添加物品共用的弹出页。
struct BagSheetView: View {
    let source: BagSource
    let sheet: BagSheet

    var body: some View {
        switch sheet {
        case .item(let x): ItemSheet(source: source, item: x)
        case .stash(let x): StashSheet(source: source, item: x)
        case .add: AddItemSheet(source: source)
        }
    }
}

private struct ItemSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let source: BagSource
    let item: BagItem

    @State private var n: Int
    @State private var to: String
    @State private var secret = false
    @State private var box: String
    @State private var name: String
    @State private var count: Int
    @State private var kind: BagKind
    @State private var note: String
    @State private var weight: String
    @State private var capacity: String
    @State private var container: Bool
    @State private var confirmDrop = false
    @State private var working = false

    init(source: BagSource, item: BagItem) {
        self.source = source
        self.item = item
        _n = State(initialValue: item.count)
        _to = State(initialValue: source.mates.first?.id ?? "")
        _box = State(initialValue: item.inside ?? "")
        _name = State(initialValue: item.name)
        _count = State(initialValue: item.count)
        _kind = State(initialValue: Backpack.kindOf(source.card.system, item))
        _note = State(initialValue: item.note ?? "")
        _weight = State(initialValue: item.weight.map(Backpack.number) ?? "")
        _capacity = State(initialValue: item.capacity.map(Backpack.number) ?? "")
        _container = State(initialValue: item.container)
    }

    private var system: RuleSystem { source.card.system }
    private var boxes: [BagItem] { source.items.filter { $0.container && $0.id != item.id } }
    private var innerCount: Int { source.items.filter { $0.inside == item.id }.count }

    private func run(_ m: ItemMsg) {
        guard !working else { return }
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await source.act(m)
                dismiss()
            } catch { app.showError(error) }
        }
    }

    private func read(_ raw: String, _ what: String) throws -> Double? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        guard let v = Double(t), (0...9999).contains(v) else { throw CocError("\(what)应为 0–9999 的数字") }
        return v
    }

    private func save() {
        do {
            var next = item
            next.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if next.name.isEmpty { throw CocError("请填写物品名称") }
            next.count = count
            // 分类没有手动改过时继续由物品表决定
            if kind != Backpack.kindOf(system, item) { next.kind = kind }
            let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
            next.note = text.isEmpty ? nil : text
            next.weight = try read(weight, "重量")
            next.capacity = try read(capacity, "容量")
            next.container = container
            run(ItemMsg(action: "edit", item: item.id, detail: next))
        } catch { app.showError(error) }
    }

    var body: some View {
        NavigationStack {
            Form {
                useSection
                if !source.mates.isEmpty { giveSection }
                if !item.container && !boxes.isEmpty { storeSection }
                editSection
            }
            .disabled(working)
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .confirmationDialog("丢弃 \(item.name)？", isPresented: $confirmDrop, titleVisibility: .visible) {
                Button("丢弃", role: .destructive) { run(ItemMsg(action: "drop", item: item.id, count: n)) }
            } message: {
                Text(innerCount > 0 ? "容器里的东西也会一起丢掉。" : "数量：\(n)")
            }
        }
    }

    private var useSection: some View {
        Section {
            let meta = bagMeta(system, item, inner: innerCount)
            Text("共 \(item.count) 件" + (meta.isEmpty ? "" : " · \(meta)")).foregroundColor(.secondary)
            if item.count > 1 { Stepper("操作数量：\(n)", value: $n, in: 1...item.count) }
            if source.stash != nil {
                Button(Backpack.kindOf(system, item) == .consumable ? "使用一份" : "使用") { run(ItemMsg(action: "use", item: item.id)) }
            }
            Button(item.equipped ? "收起" : "装备") { run(ItemMsg(action: item.equipped ? "unequip" : "equip", item: item.id)) }
            if source.stash != nil {
                Button("放入公共物品") { run(ItemMsg(action: "stash", item: item.id, count: n)) }
            }
            Button("丢弃", role: .destructive) { confirmDrop = true }
        } footer: {
            if item.count > 1 { Text("转交、放入公共物品、丢弃和存放时使用这个数量。") }
        }
    }

    private var giveSection: some View {
        Section("转交给队友") {
            Picker("转交给", selection: $to) {
                ForEach(source.mates) { m in Text(m.displayName).tag(m.id) }
            }
            Toggle("只让双方知道", isOn: $secret)
            Button("转交") { run(ItemMsg(action: "give", item: item.id, count: n, to: to, secret: secret)) }
        }
    }

    private var storeSection: some View {
        Section("存放位置") {
            Picker("放在哪里", selection: $box) {
                Text("不放进容器").tag("")
                ForEach(boxes) { b in Text(b.name).tag(b.id) }
            }
            Button("移动") { run(ItemMsg(action: "store", item: item.id, count: n, container: box)) }
        }
    }

    private var editSection: some View {
        Section("编辑物品") {
            if source.canEdit {
                TextField("名称", text: $name)
                Stepper("数量：\(count)", value: $count, in: 1...Backpack.maxCount)
            }
            Picker("分类", selection: $kind) {
                ForEach(bagKinds.map(\.kind), id: \.self) { k in Text(bagLabel(k)).tag(k) }
            }
            let guess = Backpack.known(system, item.name)?.weight
            TextField("单件重量（\(Backpack.unit(system))），\(guess.map { "留空按 \(Backpack.number($0)) 计" } ?? "留空不计")", text: $weight)
                .keyboardType(.decimalPad)
            TextField("说明：来历、效果或剩余次数", text: $note, axis: .vertical).lineLimit(2...5)
            Toggle("可以装别的东西（容器）", isOn: $container)
            if container {
                TextField("容器容量（\(Backpack.unit(system))），留空表示不限", text: $capacity).keyboardType(.decimalPad)
            }
            Button("保存修改") { save() }
        }
    }
}

private struct StashSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let source: BagSource
    let item: BagItem
    @State private var n: Int

    init(source: BagSource, item: BagItem) {
        self.source = source
        self.item = item
        _n = State(initialValue: item.count)
    }

    private func run(_ action: String) {
        Task { @MainActor in
            do {
                try await source.act(ItemMsg(action: action, item: item.id, count: n))
                dismiss()
            } catch { app.showError(error) }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if item.count > 1 { Stepper("数量：\(n)（共 \(item.count)）", value: $n, in: 1...item.count) }
                Button("取走") { run("take") }
                if source.canEdit { Button("移除", role: .destructive) { run("discard") } }
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

private struct AddItemSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let source: BagSource
    @State private var name = ""
    @State private var n = 1

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称，例如：急救包", text: $name)
                Stepper("数量：\(n)", value: $n, in: 1...Backpack.maxCount)
            }
            .navigationTitle("添加物品")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { @MainActor in
                            do {
                                try await source.act(ItemMsg(action: "add", item: text, count: n > 1 ? n : nil))
                                dismiss()
                            } catch { app.showError(error) }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// 角色卡的背包页，改动立即保存。
struct CardBagView: View {
    @EnvironmentObject private var app: AppState
    @State private var card: D101Core.Character
    @State private var limit: String
    @State private var sheet: BagSheet?
    private let onSaved: (D101Core.Character) -> Void

    init(card: D101Core.Character, onSaved: @escaping (D101Core.Character) -> Void) {
        _card = State(initialValue: card)
        _limit = State(initialValue: card.carryMax.map(Backpack.number) ?? "")
        self.onSaved = onSaved
    }

    private var limitHint: String {
        var plain = card
        plain.carryMax = nil
        return Backpack.load(plain, []).limit.map { "留空按力量计算：\(Backpack.number($0))" } ?? "留空表示不限"
    }

    private func save(_ next: D101Core.Character) throws {
        try app.store.save(next)
        card = next
        onSaved(next)
        app.refresh()
    }

    private func saveLimit() {
        do {
            let t = limit.trimmingCharacters(in: .whitespacesAndNewlines)
            var next = card
            if t.isEmpty {
                next.carryMax = nil
            } else {
                guard let v = Double(t), (0...99999).contains(v) else { throw CocError("负重上限应为 0–99999 的数字") }
                next.carryMax = v
            }
            try save(next)
            app.toastMessage = "已保存"
        } catch { app.showError(error) }
    }

    private var source: BagSource {
        BagSource(card: card, status: nil, items: card.held, stash: nil, mates: [], canAct: true, canEdit: true) { m in
            try save(try await Actions.moveOnCard(card, m).validated())
        }
    }

    var body: some View {
        List {
            Section("负重上限（\(Backpack.unit(card.system))）") {
                HStack {
                    TextField(limitHint, text: $limit).keyboardType(.decimalPad)
                    Button("保存上限") { saveLimit() }.buttonStyle(.borderless)
                }
            }
            BagSections(source: source) { sheet = $0 }
        }
        .navigationTitle("背包")
        .sheet(item: $sheet) { s in
            BagSheetView(source: source, sheet: s).environmentObject(app)
        }
    }
}
