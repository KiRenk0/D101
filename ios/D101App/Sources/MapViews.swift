import SwiftUI
import D101Core

private enum MapDialog: Identifiable {
    case place
    case goTo(MapToken)
    /// 空表示新放一件
    case prop(MapToken?)

    var id: String {
        switch self {
        case .place: return "place"
        case .goTo(let t): return "go:\(t.id)"
        case .prop(let t): return "prop:\(t?.id ?? "")"
        }
    }
}

struct MapEditTarget: Identifiable {
    let id = UUID()
    let old: MapState?
}

/// 跑团时的地图。玩家和 KP 共用，能做什么按身份决定。
struct MapPanelView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.colorScheme) private var scheme
    let table: GameTable
    let host: HostTable?
    /// 数据有变化时递增，界面据此刷新
    let version: Int
    let pointed: MapPoint?

    @StateObject private var stage = MapStage()
    @State private var mode = "move"
    @State private var shape = "circle"
    @State private var length = 2
    @State private var hide = false
    @State private var found = ""
    @State private var drag: String?
    @State private var from: Cell?
    @State private var last: Cell?
    @State private var dialog: MapDialog?
    @State private var editing: MapEditTarget?
    @State private var askSpoiler = false
    @State private var faces: [String: UIImage] = [:]

    private var theme: D101Theme { D101Theme.palette(for: app.prefs.theme, scheme: scheme) }
    private var state: GameState { table.view.state }
    private var board: MapState? { state.board }

    private var modes: [(id: String, label: String)] {
        if table.isSpectator { return [("measure", "测距")] }
        var out = [("move", "移动"), ("measure", "测距"), ("area", "范围"), ("point", "指一下")]
        if table.isKp && board?.map.fog != .off { out.append(("fog", "迷雾")) }
        return out.map { (id: $0.0, label: $0.1) }
    }
    /// 身份或地图变化后，原来的模式可能不再可用
    private var now: String { modes.contains { $0.id == mode } ? mode : modes[0].id }

    private func mine(_ t: MapToken) -> Bool {
        if table.isSpectator { return false }
        return table.isKp || t.seatId.map { table.mine.contains($0) } ?? false
    }

    var body: some View {
        VStack(spacing: 0) {
            if let b = board {
                header
                MapCanvasView(
                    state: b, stage: stage, theme: theme, label: "地图", all: table.isKp, look: look,
                    grab: { grab($0) }, drag: { move(cellAt($0)) }, drop: { drop(cellAt($0)) }
                )
                Text(hint)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                tools(b)
            } else {
                Spacer()
                Text(host == nil ? "房主还没有展开地图。" : "还没有地图。可以导入图片或新建一张；AI 主持时，战斗和潜入场面它也会自己画。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                if let host { HStack(spacing: 8) { maps(host, nil) } }
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.paperBg)
        .onAppear { loadFaces() }
        .onChange(of: version) { _ in loadFaces() }
        .onChange(of: pointed) { p in show(p) }
        .sheet(item: $dialog) { d in
            switch d {
            case .place:
                if let host { PlaceTokenSheet(host: host).environmentObject(app) }
            case .goTo(let t):
                GoToSheet(token: t) { to in try await go(t.id, to) }.environmentObject(app)
            case .prop(let t):
                if let host { PropForm(host: host, token: t, onMap: true) }
            }
        }
        .fullScreenCover(item: $editing) { t in
            if let host { MapEditorView(host: host, old: t.old).environmentObject(app) }
        }
        .alert("可能包含剧透", isPresented: $askSpoiler) {
            Button("仍要打开") { editing = MapEditTarget(old: host?.session.state.board) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("编辑时会看到整张地图，包括没探索的区域、暗门和隐藏的敌人。确定要打开吗？")
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Picker("操作", selection: Binding(get: { now }, set: { next in
                mode = next
                found = ""
                stage.clear()
            })) {
                ForEach(modes, id: \.id) { m in Text(m.label).tag(m.id) }
            }
            .pickerStyle(.segmented)
            if now == "area" {
                HStack {
                    Picker("形状", selection: $shape) {
                        Text("圆形").tag("circle")
                        Text("方形").tag("square")
                        Text("锥形").tag("cone")
                        Text("直线").tag("line")
                    }
                    .pickerStyle(.segmented)
                    Stepper("\(length) 格", value: $length, in: 0...60).fixedSize()
                }
            }
            if now == "fog" {
                Picker("迷雾", selection: $hide) {
                    Text("揭开").tag(false)
                    Text("遮住").tag(true)
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var round: Bool { shape == "circle" || shape == "square" }

    private var hint: String {
        if !found.isEmpty { return found }
        if now == "move", let id = stage.selected, let t = board?.token(id), t.prop != nil {
            let about = MapRules.propText(t)
            return "\(t.name) \(t.at.description)\(about.isEmpty ? "" : "：\(about)")"
        }
        switch now {
        case "move": return table.isKp ? "拖动棋子移动。双指缩放，拖空白处平移" : "拖动自己的棋子移动。双指缩放，拖空白处平移"
        case "measure": return "从一格拖到另一格，查看距离和视线"
        case "area": return round ? "点一下中心，查看范围里有谁" : "从起点拖向目标，查看范围里有谁"
        case "point": return "点一个格子，所有人都会看到几秒"
        default: return "在地图上拖出一块区域"
        }
    }

    /// 除了拖动，也可以选棋子再填坐标；读屏时用这一行。
    private func tools(_ b: MapState) -> some View {
        let movable = b.tokens.filter { mine($0) }
        let chosen = movable.first { $0.id == stage.selected } ?? movable.first
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if now == "move", let t = chosen {
                    Picker("选择棋子", selection: Binding(get: { t.id }, set: { stage.selected = $0 })) {
                        ForEach(movable) { x in Text("\(x.name) \(x.at.description)").tag(x.id) }
                    }
                    .pickerStyle(.menu)
                    Button("移到…") { dialog = .goTo(t) }
                    if table.isKp {
                        if t.prop != nil { Button("修改物件") { dialog = .prop(t) } }
                        if t.seatId == nil {
                            Button(t.hidden ? "现身" : "隐藏") { act("move_token", ["token": .string(t.id), "hidden": .bool(!t.hidden)]) }
                        }
                        Button("移除棋子") { act("move_token", ["token": .string(t.id), "remove": .bool(true)]) }
                    }
                }
                if !stage.auto { Button("看全图") { stage.auto = true } }
                if let host {
                    if table.isKp {
                        Button { dialog = .place } label: { Label("放置棋子", systemImage: "plus") }
                        sceneButtons(b)
                    }
                    maps(host, b)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    /// 分头行动时不能改动共用的地图。
    @ViewBuilder
    private func sceneButtons(_ b: MapState) -> some View {
        let dark = b.map.dark
        Button { dialog = .prop(nil) } label: { Label("放置物件", systemImage: "shippingbox") }
            .disabled(state.split != nil)
        Button { act("set_light", ["dark": .bool(!dark)]) } label: {
            Label(dark ? "恢复明亮" : "全图变暗", systemImage: dark ? "sun.max" : "moon")
        }
        .disabled(state.split != nil)
    }

    @ViewBuilder
    private func maps(_ host: HostTable, _ b: MapState?) -> some View {
        let all = host.session.state.maps
        if !all.isEmpty {
            Menu {
                ForEach(all.map(\.map), id: \.id) { m in
                    Button(m.title) { act("switch_map", ["title": .string(m.id)]) }
                }
                if b != nil { Button("收起地图") { act("switch_map", [:]) } }
            } label: {
                Label(b?.map.title ?? "选择地图", systemImage: "map")
            }
        }
        Button { editing = MapEditTarget(old: nil) } label: { Label("新建地图", systemImage: "plus.rectangle") }
            .disabled(table.busy)
        if b != nil {
            Button {
                if table.isKp { editing = MapEditTarget(old: host.session.state.board) } else { askSpoiler = true }
            } label: { Label("编辑地图", systemImage: "pencil") }
                .disabled(table.busy)
        }
    }

    // MARK: 数据

    private func look(_ t: MapToken) -> TokenLook {
        let s = state
        var turn: Combatant?
        if let c = s.combat, c.order.indices.contains(c.turn) { turn = c.order[c.turn] }
        if let id = t.seatId {
            let c = s.seat(id)?.character
            var out = TokenLook(color: theme.accent, current: turn?.seatId == id)
            if let st = s.status[id] {
                out.down = st.life != .ok
                if let c, c.derived.hpMax > 0 { out.life = Double(st.hp) / Double(c.derived.hpMax) }
            }
            if let url = c?.avatar { out.face = faces[url] }
            return out
        }
        let foe = s.combat?.order.first { $0.seatId == nil && $0.name == t.name }
        var out = TokenLook(color: foe == nil ? theme.subtleText : .red)
        out.current = turn != nil && turn?.seatId == nil && turn?.name == t.name
        out.down = foe?.hp == 0 || foe?.injury == "已倒下"
        if table.isKp, let hp = foe?.hp, let top = foe?.hpMax, top > 0 { out.life = Double(hp) / Double(top) }
        return out
    }

    /// 头像只解码一次。
    private func loadFaces() {
        for seat in state.investigators {
            guard let url = seat.character?.avatar, faces[url] == nil, let img = decodeDataUrlImage(url) else { continue }
            faces[url] = img
        }
    }

    private func show(_ p: MapPoint?) {
        guard let p else { return }
        stage.ping = p
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if stage.ping?.id == p.id { stage.ping = nil }
        }
    }

    private func attempt(_ run: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await run() } catch { app.showError(error) }
        }
    }

    private func act(_ name: String, _ args: [String: JsonValue]) {
        guard let host else { return }
        attempt { _ = try await host.session.act(name: name, args: args) }
    }

    // MARK: 手势

    private func has(_ b: MapState, _ c: Cell) -> Bool { c.x >= 0 && c.y >= 0 && c.x < b.map.width && c.y < b.map.height }

    private func grab(_ p: CGPoint) -> Bool {
        guard let b = board else { return false }
        let c = cellAt(p)
        if !has(b, c) { return false }
        from = c
        last = nil
        switch now {
        case "point":
            attempt { try table.point(at: c.description) }
        case "move":
            // 人和不挡路的物件可能在同一格，先选人
            let here = b.tokens.filter { $0.cells.contains(c) }
            guard let t = here.last(where: { $0.prop == nil }) ?? here.last else { return false }
            stage.selected = t.id
            drag = mine(t) ? t.id : nil
            return drag != nil
        default:
            move(c, from: c)
        }
        return true
    }

    private func move(_ c: Cell) {
        if let from { move(c, from: from) }
    }

    private func move(_ c: Cell, from a: Cell) {
        guard let b = board, c != last, has(b, c) else { return }
        last = c
        let grid = b.grid()
        switch now {
        case "move":
            guard let id = drag, let t = b.token(id) else { return }
            stage.route = c == t.at ? nil : preview(b, t, c)
        case "measure":
            let sees = grid.sees(a, c)
            stage.route = MapRoute(from: a, cells: [c], text: MapRules.length(b.map, MapGrid.distance(a, c)) + (sees ? "" : "，视线被挡"), good: sees)
        case "area":
            guard let list = try? grid.area(shape, round ? c : a, length, toward: c) else {
                stage.highlight = []
                return
            }
            let cells = Set(list)
            stage.highlight = cells
            let hit = b.tokens.filter { t in t.cells.contains { cells.contains($0) } }.map(\.name).joined(separator: "、")
            found = "范围共 \(cells.count) 格：\(hit.isEmpty ? "没有棋子" : hit)"
        case "fog":
            stage.box = (a, c)
        default:
            break
        }
    }

    private func preview(_ b: MapState, _ t: MapToken, _ c: Cell) -> MapRoute {
        let s = state
        guard let plan = try? MapActions.planMove(s, b, t, to: c, player: !table.isKp) else {
            return MapRoute(from: t.at, cells: [c], text: table.isKp ? "走不到，松手直接放下" : "走不到", good: table.isKp)
        }
        let cost = plan.path.cost
        let card = t.seatId.flatMap { s.seat($0)?.character }
        var text = MapRules.length(b.map, cost)
        var good = true
        if let left = MapRules.left(t, card, b.map, s.combat) {
            text += "，剩 \(max(0, left - cost)) 格"
            good = cost <= left
        }
        return MapRoute(from: t.at, cells: plan.path.cells, text: text, good: good)
    }

    private func drop(_ c: Cell) {
        // 测距和范围的结果留在图上，下次操作时再清掉
        if now == "measure" || now == "area" { return }
        let box = stage.box
        stage.clear()
        if now == "fog", let (a, z) = box {
            act("reveal_map", ["from": .string(a.description), "to": .string(z.description), "hide": .bool(hide)])
        }
        let held = drag
        drag = nil
        guard now == "move", let id = held, last != nil, let b = board, has(b, c), let t = b.token(id), t.at != c else { return }
        attempt { try await go(id, c) }
    }

    private func go(_ id: String, _ to: Cell) async throws {
        guard table.isKp, let host else { return try await table.stepToken(seatId: id, to: to.description) }
        // KP 拖到走不到的地方时直接放下；只是移动力不够则提示
        var force = false
        if let b = board, let t = b.token(id), state.combat != nil {
            force = (try? MapActions.planMove(state, b, t, to: to, player: false)) == nil
        }
        _ = try await host.session.act(name: "move_token", args: ["token": .string(id), "to": .string(to.description), "force": .bool(force)])
    }
}

/// 手机上占满屏幕的地图页。
struct MapScreen: View {
    @Environment(\.dismiss) private var dismiss
    let table: GameTable
    let host: HostTable?
    let version: Int
    let pointed: MapPoint?

    var body: some View {
        NavigationStack {
            MapPanelView(table: table, host: host, version: version, pointed: pointed)
                .navigationTitle(table.view.state.board?.map.title ?? "地图")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                }
        }
    }
}

private struct GoToSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let token: MapToken
    let go: @MainActor (Cell) async throws -> Void
    @State private var to = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("现在在 \(token.at.description)") {
                    TextField("目标格子，例如 C5", text: $to).autocorrectionDisabled()
                }
            }
            .navigationTitle("移动\(token.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("移动") {
                        Task { @MainActor in
                            do {
                                try await go(try Cell.parse(to))
                                dismiss()
                            } catch { app.showError(error) }
                        }
                    }
                    .disabled(to.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct PlaceTokenSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    let host: HostTable
    @State private var name = ""
    @State private var at = ""
    @State private var size = 1
    @State private var hidden = false

    private var foes: [String] {
        var seen = Set<String>()
        let all = (host.session.state.combat?.order ?? []).filter { $0.seatId == nil }.map(\.name)
        return all.filter { seen.insert($0).inserted }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名字，例如：食尸鬼", text: $name)
                    if !foes.isEmpty {
                        Menu("从战斗中的敌人选择") {
                            ForEach(foes, id: \.self) { f in Button(f) { name = f } }
                        }
                    }
                    TextField("格子，例如 C5", text: $at).autocorrectionDisabled()
                    Stepper("占地 \(size)×\(size) 格", value: $size, in: 1...4)
                    Toggle("先隐藏，玩家看不到", isOn: $hidden)
                } footer: {
                    Text("与战斗序列里的名字相同时，会显示伤势和轮次。")
                }
            }
            .navigationTitle("放置棋子")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("放置") {
                        let args: [String: JsonValue] = ["token": .string(name), "to": .string(at), "size": .number(Double(size)), "hidden": .bool(hidden)]
                        Task { @MainActor in
                            do {
                                _ = try await host.session.act(name: "move_token", args: args)
                                dismiss()
                            } catch { app.showError(error) }
                        }
                    }
                    .disabled(name.isEmpty || at.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
