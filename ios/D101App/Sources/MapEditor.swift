import PhotosUI
import SwiftUI
import D101Core

/// 正在编辑的地图。保存之前不影响正在玩的地图。
@MainActor
final class MapDraft: ObservableObject {
    enum Ask: Identifiable {
        case room(Cell, Cell)
        case label(Cell)

        var id: String {
            switch self {
            case .room(let a, let b): return "room:\(a)-\(b)"
            case .label(let c): return "label:\(c)"
            }
        }
    }

    @Published private(set) var map: BattleMap
    @Published private(set) var head: String
    @Published private(set) var tiles: [String: String]
    @Published private(set) var image: UIImage?
    @Published private(set) var undo: [BattleMap] = []
    @Published var notes: [String]?
    @Published var tool = "wall"
    @Published var columns: Int
    @Published var rows: Int
    @Published var ask: Ask?
    private(set) var dirty = false
    private var pictured = false
    let stage = MapStage()
    let old: MapState?
    private let host: HostTable
    private var edge: EdgeKey?
    private var from: Cell?

    init(host: HostTable, old: MapState?) {
        self.host = host
        self.old = old
        var m = old?.map ?? BattleMap.blank(20, 15)
        if old == nil {
            let scale = MapRules.scale(host.system)
            let scene = String((host.view.state.scene?.title ?? "").prefix(60))
            m.title = scene.isEmpty ? "新地图" : scene
            m.cellSize = scale.size
            m.unit = scale.unit
            m.fog = .sight
        }
        map = m
        head = old?.tileHead ?? ""
        tiles = old?.tiles ?? [:]
        columns = m.width
        rows = m.height
    }

    var state: MapState { MapState(map: map, tokens: old?.tokens ?? [], tileHead: head, tiles: tiles) }

    /// 名称、单位等直接改，不计入撤销
    func set(_ body: (inout BattleMap) -> Void) {
        body(&map)
        dirty = true
    }

    private func change(_ next: BattleMap) {
        if next == map { return }
        undo.append(map)
        map = next
        dirty = true
    }

    // MARK: 大小与底图

    func resize() async {
        var next = map
        next.width = columns
        next.height = rows
        // 保留左上角重叠的部分
        next.rows = (0..<rows).map { y in
            let line = y < map.rows.count ? String(map.rows[y].prefix(columns)) : ""
            return line + String(repeating: ".", count: columns - line.count)
        }
        next.edges = map.edges.filter { $0.x <= columns && $0.y <= rows }
        next.labels = map.labels.filter { $0.x < columns && $0.y < rows }
        next.areas = map.areas.filter { a in
            guard let (_, q) = try? BattleMap.box(a) else { return false }
            return q.x < columns && q.y < rows
        }
        change(next)
        await recut(image)
    }

    /// 大小变过后重新切底图；图片不在手边时只能去掉。
    private func recut(_ source: UIImage?) async {
        columns = map.width
        rows = map.height
        if let source {
            let w = map.width, h = map.height
            let made = await Task.detached(priority: .userInitiated) { MapImages.cut(source, columns: w, rows: h) }.value
            head = made.head
            tiles = made.tiles
        } else if let old, old.map.width == map.width, old.map.height == map.height {
            head = old.tileHead
            tiles = old.tiles
        } else {
            head = ""
            tiles = [:]
        }
        pictured = true
    }

    func dropPicture() {
        image = nil
        head = ""
        tiles = [:]
        pictured = true
        dirty = true
    }

    /// 换上底图，行数按图片比例推算。
    func load(_ data: Data) async throws {
        let source = try await Task.detached(priority: .userInitiated) { try MapImages.load(data) }.value
        let ratio = source.size.height / source.size.width
        let w = ratio <= 1 ? max(map.width, 20) : min(BattleMap.maxSide, max(3, Int(20 / ratio)))
        let h = min(BattleMap.maxSide, max(3, Int((CGFloat(w) * ratio).rounded())))
        var next = BattleMap.blank(w, h)
        next.id = map.id
        next.title = map.title
        next.cellSize = map.cellSize
        next.unit = map.unit
        next.fog = map.fog
        next.dark = map.dark
        change(next)
        await recut(source)
        image = source
    }

    func read() async throws {
        guard let image else { return }
        let w = map.width, h = map.height
        let work = Task.detached(priority: .userInitiated) { MapImages.withGrid(image, columns: w, rows: h) }
        guard let shown = await work.value else { throw CocError("无法处理这张图片") }
        let (draft, skipped) = try await host.readMap(picture: shown, width: w, height: h)
        var next = map
        next.rows = draft.rows
        next.edges = draft.edges
        next.labels = draft.labels
        next.areas = draft.areas
        change(next)
        notes = skipped
    }

    func back() async {
        guard let last = undo.popLast() else { return }
        let resized = last.width != map.width || last.height != map.height
        map = last
        if resized { await recut(image) }
    }

    func save() async throws {
        var next = map
        next.title = map.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var args: [String: JsonValue] = ["map": try JsonValue.from(next)]
        if pictured {
            args["tiles"] = .object(tiles.mapValues { .string($0) })
            args["tile_head"] = .string(head)
        }
        _ = try await host.session.act(name: "edit_map", args: args)
    }

    // MARK: 画图

    private var onEdges: Bool { ["wall", "door", "window", "erase"].contains(tool) }

    /// 离这一点最近的格子边。
    private func near(_ p: CGPoint) -> EdgeKey {
        let c = cellAt(p)
        let x = p.x - CGFloat(c.x), y = p.y - CGFloat(c.y)
        var best = (far: y, key: EdgeKey(c.x, c.y, "n"))
        if x < best.far { best = (x, EdgeKey(c.x, c.y, "w")) }
        if 1 - y < best.far { best = (1 - y, EdgeKey(c.x, c.y + 1, "n")) }
        if 1 - x < best.far { best = (1 - x, EdgeKey(c.x + 1, c.y, "w")) }
        return best.key
    }

    func grab(_ p: CGPoint) -> Bool {
        let c = cellAt(p)
        if c.x < 0 || c.y < 0 || c.x >= map.width || c.y >= map.height { return false }
        from = c
        edge = nil
        if onEdges { paint(p) } else if tool == "label" { ask = .label(c) } else { stage.box = (c, c) }
        return true
    }

    func drag(_ p: CGPoint) {
        if onEdges {
            if tool != "door" { paint(p) }
            return
        }
        guard let from, tool != "label" else { return }
        let c = cellAt(p)
        stage.box = (from, Cell(min(map.width - 1, max(0, c.x)), min(map.height - 1, max(0, c.y))))
    }

    func finish() {
        let done = stage.box
        stage.clear()
        from = nil
        edge = nil
        guard let (a, b) = done else { return }
        let (p, q) = BattleMap.corners(a, b)
        if tool == "room" {
            ask = .room(p, q)
            return
        }
        var next = map
        switch tool {
        case "solid": next.rows = filled(p, q, "#")
        case "obstacle": next.rows = filled(p, q, "o")
        case "rough": next.rows = filled(p, q, "~")
        default: next.rows = filled(p, q, ".")
        }
        change(next)
    }

    private func filled(_ p: Cell, _ q: Cell, _ mark: String) -> [String] {
        map.rows.enumerated().map { y, r in
            if y < p.y || y > q.y { return r }
            return String(r.prefix(p.x)) + String(repeating: mark, count: q.x - p.x + 1) + String(r.dropFirst(q.x + 1))
        }
    }

    private func paint(_ p: CGPoint) {
        let e = near(p)
        if e == edge || e.x < 0 || e.y < 0 || e.x > map.width || e.y > map.height { return }
        edge = e
        let had = map.edges.first { $0.key == e }
        var made: MapEdge?
        switch tool {
        case "erase": made = nil
        case "window": made = MapEdge(e, .window)
        case "door":
            if let had, had.kind == .door {
                made = had.secret ? MapEdge(e, .door, open: true) : MapEdge(e, .door, secret: !had.open)
            } else {
                made = MapEdge(e, .door)
            }
        default: made = MapEdge(e, .wall)
        }
        if made == had { return }
        var next = map
        next.edges.removeAll { $0.key == e }
        if let made { next.edges.append(made) }
        change(next)
    }

    func addRoom(_ p: Cell, _ q: Cell, name: String) {
        var keys: [EdgeKey] = []
        for x in p.x...q.x { keys += [EdgeKey(x, p.y, "n"), EdgeKey(x, q.y + 1, "n")] }
        for y in p.y...q.y { keys += [EdgeKey(p.x, y, "w"), EdgeKey(q.x + 1, y, "w")] }
        // 与相邻房间共用的边上已有的门窗保留
        let taken = Set(map.edges.map(\.key))
        var next = map
        next.rows = filled(p, q, ".")
        for k in keys where !taken.contains(k) { next.edges.append(MapEdge(k, .wall)) }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { next.areas.append(PlanRoom(name: String(title.prefix(60)), from: p.description, to: q.description)) }
        change(next)
    }

    func label(at c: Cell) -> MapLabel? { map.labels.first { $0.x == c.x && $0.y == c.y } }

    func setLabel(_ c: Cell, _ text: String, secret: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = map
        next.labels.removeAll { $0.x == c.x && $0.y == c.y }
        if !t.isEmpty { next.labels.append(MapLabel(x: c.x, y: c.y, text: String(t.prefix(80)), secret: secret)) }
        change(next)
    }
}

/// 新建、导入和编辑地图。
struct MapEditorView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @StateObject private var draft: MapDraft
    @StateObject private var preview = MapStage()
    @State private var page: String
    @State private var photo: PhotosPickerItem?
    @State private var working = ""
    @State private var distance: String
    @State private var askLeave = false

    init(host: HostTable, old: MapState?) {
        let d = MapDraft(host: host, old: old)
        _draft = StateObject(wrappedValue: d)
        _page = State(initialValue: old == nil ? "setup" : "draw")
        _distance = State(initialValue: Backpack.number(d.map.cellSize))
    }

    private var theme: D101Theme { D101Theme.palette(for: app.prefs.theme, scheme: scheme) }

    private func run(_ what: String, _ body: @escaping @MainActor () async throws -> Void) {
        if !working.isEmpty { return }
        working = what
        Task { @MainActor in
            do { try await body() } catch { app.showError(error) }
            working = ""
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("页面", selection: $page) {
                    Text("设置").tag("setup")
                    Text("画图").tag("draw")
                }
                .pickerStyle(.segmented)
                .padding(12)
                if page == "setup" { setup } else { drawing }
            }
            .navigationTitle(draft.old == nil ? "新建地图" : "编辑地图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if draft.dirty { askLeave = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        run("保存中…") {
                            try await draft.save()
                            dismiss()
                        }
                    }
                    .disabled(!working.isEmpty)
                }
            }
            .alert("放弃对地图的修改？", isPresented: $askLeave) {
                Button("放弃", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
            .sheet(item: $draft.ask) { a in MapAskSheet(draft: draft, ask: a) }
            .onChange(of: photo) { item in
                guard let item else { return }
                photo = nil
                run("处理中…") {
                    guard let raw = try await item.loadTransferable(type: Data.self) else { throw CocError("无法读取这张图片") }
                    try await draft.load(raw)
                }
            }
        }
    }

    private var setup: some View {
        Form {
            Section("名称（玩家可见）") {
                TextField("名称", text: Binding(get: { draft.map.title }, set: { v in draft.set { $0.title = String(v.prefix(60)) } }))
            }
            Section {
                if !draft.tiles.isEmpty {
                    MapCanvasView(state: draft.state, stage: preview, theme: theme, label: "底图预览", all: true)
                        .frame(height: 240)
                        .allowsHitTesting(false)
                }
                PhotosPicker(selection: $photo, matching: .images) { Label("选择图片", systemImage: "photo") }
                if !draft.tiles.isEmpty { Button("去掉底图", role: .destructive) { draft.dropPicture() } }
                if draft.image != nil {
                    Button {
                        run("正在看图…") {
                            try await draft.read()
                            page = "draw"
                        }
                    } label: { Label("让 AI 读图", systemImage: "sparkles") }
                }
                if !working.isEmpty { HStack { ProgressView(); Text(working).foregroundColor(.secondary) } }
            } header: {
                Text("底图")
            } footer: {
                Text("导入图片后先核对列数和行数，让网格与图对齐，再让 AI 整理或手动画墙。")
            }
            .disabled(!working.isEmpty)
            Section("网格") {
                Stepper("列数 \(draft.columns)", value: $draft.columns, in: 3...BattleMap.maxSide)
                Stepper("行数 \(draft.rows)", value: $draft.rows, in: 3...BattleMap.maxSide)
                Button("应用大小") { run("处理中…") { await draft.resize() } }
                    .disabled(draft.columns == draft.map.width && draft.rows == draft.map.height)
                HStack {
                    Text("每格距离")
                    TextField("距离", text: $distance)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: distance) { v in
                            if let n = Double(v), n > 0, n <= 1000 { draft.set { $0.cellSize = n } }
                        }
                    TextField("单位", text: Binding(get: { draft.map.unit }, set: { v in draft.set { $0.unit = String(v.prefix(6)) } })).frame(width: 60)
                }
            }
            Section {
                Picker("迷雾", selection: Binding(get: { draft.map.fog }, set: { v in draft.set { $0.fog = v } })) {
                    Text("按角色视线自动探索").tag(FogMode.sight)
                    Text("由主持人揭开").tag(FogMode.manual)
                    Text("全部可见").tag(FogMode.off)
                }
            }
        }
    }

    private let toolList: [(id: String, label: String)] = [
        ("wall", "墙"), ("door", "门"), ("window", "窗"), ("erase", "擦掉墙"), ("solid", "实心"),
        ("obstacle", "障碍"), ("rough", "难走"), ("floor", "地面"), ("room", "房间"), ("label", "标注"),
    ]

    private var toolHint: String {
        switch draft.tool {
        case "wall", "window": return "点格子的边，或沿着边拖动，连续画出来"
        case "door": return "点格子的边开一扇门；再点一次变成暗门，第三次打开"
        case "erase": return "点或拖过格子的边，擦掉墙和门"
        case "room": return "拖出一个矩形，四周自动砌墙并命名"
        case "label": return "点一个格子写标注，点已有的可以修改或删除"
        default: return "拖出一块区域，填上这种地形"
        }
    }

    private var drawing: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(toolList, id: \.id) { t in
                        Button(t.label) { draft.tool = t.id }
                            .buttonStyle(.bordered)
                            .tint(draft.tool == t.id ? theme.accent : Color.secondary)
                    }
                }
                .padding(.horizontal, 12)
            }
            if let notes = draft.notes {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI 整理好了草稿，请对照底图核对再保存").font(.footnote.weight(.semibold))
                    Text("墙、门和障碍画错的地方可以直接改，也可以撤销。").font(.caption).foregroundColor(.secondary)
                    ForEach(Array(notes.prefix(5).enumerated()), id: \.offset) { _, n in
                        Text("· 已跳过：\(n)").font(.caption).foregroundColor(.secondary)
                    }
                    Button("知道了") { draft.notes = nil }.font(.footnote)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.cardBg, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
            }
            MapEditorCanvas(draft: draft, stage: draft.stage, theme: theme)
            HStack {
                Text(toolHint).font(.caption).foregroundColor(.secondary)
                Spacer()
                Button("撤销") { run("处理中…") { await draft.back() } }
                    .buttonStyle(.bordered)
                    .disabled(draft.undo.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

private struct MapEditorCanvas: View {
    @ObservedObject var draft: MapDraft
    @ObservedObject var stage: MapStage
    let theme: D101Theme

    var body: some View {
        MapCanvasView(
            state: draft.state, stage: stage, theme: theme, label: "地图画布", all: true,
            grab: { draft.grab($0) }, drag: { draft.drag($0) }, drop: { _ in draft.finish() }
        )
        .overlay(alignment: .topTrailing) {
            if !stage.auto {
                Button("看全图") { stage.auto = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(8)
            }
        }
    }
}

private struct MapAskSheet: View {
    @Environment(\.dismiss) private var dismiss
    let draft: MapDraft
    let ask: MapDraft.Ask
    @State private var text: String
    @State private var secret: Bool

    init(draft: MapDraft, ask: MapDraft.Ask) {
        self.draft = draft
        self.ask = ask
        var had: MapLabel?
        if case .label(let c) = ask { had = draft.label(at: c) }
        _text = State(initialValue: had?.text ?? "")
        _secret = State(initialValue: had?.secret ?? false)
    }

    private var title: String {
        switch ask {
        case .room: return "画一个房间"
        case .label(let c): return "\(c.description) 的标注"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                switch ask {
                case .room:
                    Section {
                        TextField("房间名称", text: $text)
                    } footer: {
                        Text("名称玩家全部探索后能看到，可以不填。")
                    }
                case .label:
                    Section {
                        TextField("标注文字", text: $text)
                        Toggle("只有主持人能看到", isOn: $secret)
                    } footer: {
                        Text("留空表示删除。")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        switch ask {
                        case .room(let p, let q): draft.addRoom(p, q, name: text)
                        case .label(let c): draft.setLabel(c, text, secret: secret)
                        }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
