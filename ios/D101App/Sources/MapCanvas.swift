import SwiftUI
import UIKit
import D101Core

// MARK: - 底图

/// 底图的切片、拼合与坐标网格。
enum MapImages {
    private static func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { body($0.cgContext) }
    }

    /// 缩到适合切片的大小，顺便把方向摆正。
    static func load(_ data: Data) throws -> UIImage {
        guard let img = UIImage(data: data), img.size.width > 0, img.size.height > 0 else { throw CocError("无法读取这张图片") }
        let k = min(1, 3000 / max(img.size.width, img.size.height))
        let size = CGSize(width: (img.size.width * k).rounded(), height: (img.size.height * k).rounded())
        return draw(size) { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// 底图编码后的总长度上限。太大时存档和联机都会变慢
    private static let maxTotal = 2_000_000

    /// 按格切成小图，总量超过上限时缩小每格的图。
    static func cut(_ image: UIImage, columns: Int, rows: Int) -> (head: String, tiles: [String: String]) {
        var side = min(48, max(16, Int(image.size.width) / columns))
        while true {
            let made = cut(image, columns: columns, rows: rows, side: side)
            if side <= 12 || made.tiles.values.reduce(0, { $0 + $1.utf8.count }) <= maxTotal { return made }
            side = side * 3 / 4
        }
    }

    /// 各小图开头相同的部分只存一次。
    private static func cut(_ image: UIImage, columns: Int, rows: Int, side: Int) -> (head: String, tiles: [String: String]) {
        let size = CGSize(width: side * columns, height: side * rows)
        let whole = draw(size) { cg in
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let source = whole.cgImage else { return ("", [:]) }
        var all: [(key: String, data: Data)] = []
        for y in 0..<rows {
            for x in 0..<columns {
                let r = CGRect(x: x * side, y: y * side, width: side, height: side)
                guard let part = source.cropping(to: r), let jpeg = UIImage(cgImage: part).jpegData(compressionQuality: 0.75) else { continue }
                all.append((Cell(x, y).description, jpeg))
            }
        }
        guard let first = all.first?.data else { return ("", [:]) }
        var same = first.count
        for t in all {
            var i = 0
            while i < same && i < t.data.count && t.data[i] == first[i] { i += 1 }
            same = i
        }
        // 三个字节一组才能直接拼接 base64
        same = same / 3 * 3
        var tiles: [String: String] = [:]
        for t in all { tiles[t.key] = t.data.subdata(in: same..<t.data.count).base64EncodedString() }
        return (first.subdata(in: 0..<same).base64EncodedString(), tiles)
    }

    /// 在图上叠加坐标网格，供模型读图。长边不超过 1568 像素。
    static func withGrid(_ image: UIImage, columns: Int, rows: Int) -> String? {
        let side = CGFloat(min(80, max(24, 1520 / max(columns, rows))))
        let edge: CGFloat = 24
        let size = CGSize(width: edge + side * CGFloat(columns), height: edge + side * CGFloat(rows))
        let out = draw(size) { cg in
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(x: edge, y: edge, width: size.width - edge, height: size.height - edge))
            cg.setStrokeColor(UIColor(red: 1, green: 0, blue: 0.31, alpha: 0.6).cgColor)
            cg.setLineWidth(1)
            for x in 0...columns {
                let at = edge + CGFloat(x) * side
                cg.strokeLineSegments(between: [CGPoint(x: at, y: 0), CGPoint(x: at, y: size.height)])
            }
            for y in 0...rows {
                let at = edge + CGFloat(y) * side
                cg.strokeLineSegments(between: [CGPoint(x: 0, y: at), CGPoint(x: size.width, y: at)])
            }
            let style: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black]
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat) {
                let t = text as NSString
                let s = t.size(withAttributes: style)
                t.draw(at: CGPoint(x: x - s.width / 2, y: y - s.height / 2), withAttributes: style)
            }
            for x in 0..<columns { label(String(Cell(x, 0).description.dropLast()), edge + (CGFloat(x) + 0.5) * side, edge / 2) }
            for y in 0..<rows { label("\(y + 1)", edge / 2, edge + (CGFloat(y) + 0.5) * side) }
        }
        return out.jpegData(compressionQuality: 0.85).map { "data:image/jpeg;base64,\($0.base64EncodedString())" }
    }

    /// 把小图画到整张上。base 为已有的整张，只补画给出的格子。
    static func paint(_ s: MapState, base: UIImage?, only: [String: String]) -> UIImage {
        // 每格最多 48 像素；地图大时缩小，整张不超过 1920
        let side = min(48, 1920 / max(s.map.width, s.map.height, 1))
        let size = CGSize(width: side * s.map.width, height: side * s.map.height)
        return draw(size) { _ in
            base?.draw(in: CGRect(origin: .zero, size: size))
            for (key, rest) in only {
                guard let c = try? Cell.parse(key), let raw = Data(base64Encoded: s.tileHead + rest), let img = UIImage(data: raw) else { continue }
                img.draw(in: CGRect(x: c.x * side, y: c.y * side, width: side, height: side))
            }
        }
    }

    /// 当前地图带坐标的底图，没有底图时为空。
    static func picture(_ s: MapState) async -> String? {
        if s.tiles.isEmpty { return nil }
        let work = Task.detached(priority: .userInitiated) { () -> String? in
            withGrid(paint(s, base: nil, only: s.tiles), columns: s.map.width, rows: s.map.height)
        }
        return await work.value
    }
}

/// 拼好的整张底图。新揭开的和换过图的格子补画上去，不重新拼。
@MainActor
final class TileSheet: ObservableObject {
    struct Key: Equatable {
        let head: String
        let tiles: [String: String]
        let width: Int
        let height: Int

        init(_ s: MapState) {
            head = s.tileHead
            tiles = s.tiles
            width = s.map.width
            height = s.map.height
        }
    }

    @Published private(set) var image: UIImage?
    private var drawn: Key?

    func update(_ s: MapState) async {
        let key = Key(s)
        if drawn == key { return }
        if key.tiles.isEmpty {
            drawn = key
            image = nil
            return
        }
        var base: UIImage?
        var fresh = key.tiles
        if let old = drawn, old.head == key.head, old.width == key.width, old.height == key.height, old.tiles.keys.allSatisfy({ key.tiles[$0] != nil }) {
            base = image
            fresh = key.tiles.filter { old.tiles[$0.key] != $0.value }
        }
        let start = base, only = fresh
        let work = Task.detached(priority: .userInitiated) { MapImages.paint(s, base: start, only: only) }
        let done = await work.value
        if Task.isCancelled { return }
        drawn = key
        image = done
    }
}

// MARK: - 状态

/// 棋子怎样画。由使用者按战斗和角色状态算好。
struct TokenLook {
    var color: Color
    var current = false
    var down = false
    /// 生命比例；不该知道时为空
    var life: Double?
    var face: UIImage?
}

struct MapRoute {
    let from: Cell
    let cells: [Cell]
    let text: String
    let good: Bool
}

/// 可缩放画布的位置，地图和线索墙共用。
@MainActor
class ZoomStage: ObservableObject {
    private let least: CGFloat
    private let most: CGFloat
    /// 每单位几点，与左上角的位置
    @Published var scale: CGFloat = 0
    @Published var origin: CGPoint = .zero
    /// 用户还没有自己缩放或平移，画布变化时继续显示整张地图
    @Published var auto = true
    @Published var selected: String?

    init(least: CGFloat, most: CGFloat) {
        self.least = least
        self.most = most
    }

    /// 放弃正在进行的操作
    func clear() {}

    func zoom(_ by: CGFloat, _ at: CGPoint) {
        guard scale > 0 else { return }
        let next = min(most, max(least, scale * by))
        let k = next / scale
        origin = CGPoint(x: at.x - (at.x - origin.x) * k, y: at.y - (at.y - origin.y) * k)
        scale = next
        auto = false
    }

    func pan(_ d: CGPoint) {
        origin = CGPoint(x: origin.x + d.x, y: origin.y + d.y)
        auto = false
    }

    /// 换算成画布里的单位，可以带小数
    func toMap(_ p: CGPoint) -> CGPoint {
        scale > 0 ? CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale) : CGPoint(x: -1, y: -1)
    }
}

/// 地图的缩放位置和正在进行的操作，每格为一个单位。
@MainActor
final class MapStage: ZoomStage {
    @Published var highlight: Set<Cell> = []
    @Published var route: MapRoute?
    /// 正在画的矩形
    @Published var box: (Cell, Cell)?
    @Published var ping: MapPoint?
    private var size: CGSize = .zero

    init() { super.init(least: 4, most: 120) }

    override func clear() {
        highlight = []
        route = nil
        box = nil
    }

    func fit(_ next: CGSize? = nil, _ m: BattleMap) {
        if let next { size = next }
        guard size.width > 0, size.height > 0, m.width > 0, m.height > 0 else { return }
        scale = min(size.width / (CGFloat(m.width) + 0.6), size.height / (CGFloat(m.height) + 0.6))
        origin = CGPoint(x: (size.width - CGFloat(m.width) * scale) / 2, y: (size.height - CGFloat(m.height) * scale) / 2)
        auto = true
    }

    func resized(_ next: CGSize, _ m: BattleMap) {
        size = next
        if auto || scale <= 0 { fit(next, m) }
    }
}

func cellAt(_ p: CGPoint) -> Cell { Cell(Int(p.x.rounded(.down)), Int(p.y.rounded(.down))) }

// MARK: - 手势

/// 单指操作交给使用者，没有接手时平移；双指缩放和平移。
struct MapTouch: UIViewRepresentable {
    let stage: ZoomStage
    /// 按下并开始操作时调用，坐标已换算成画布里的单位，返回 true 表示接手
    let grab: (CGPoint) -> Bool
    let drag: (CGPoint) -> Void
    let drop: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let c = context.coordinator
        v.addGestureRecognizer(UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped(_:))))
        let one = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.moved(_:)))
        one.maximumNumberOfTouches = 1
        v.addGestureRecognizer(one)
        let two = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.panned(_:)))
        two.minimumNumberOfTouches = 2
        two.delegate = c
        v.addGestureRecognizer(two)
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinched(_:)))
        pinch.delegate = c
        v.addGestureRecognizer(pinch)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.host = self }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var host: MapTouch
        private var held = false
        /// 单指操作中途落下第二根手指：这次单指作废，直到抬起
        private var blocked = false

        init(_ host: MapTouch) { self.host = host }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            let p = host.stage.toMap(g.location(in: g.view))
            if host.grab(p) { host.drop(p) }
        }

        @objc func moved(_ g: UIPanGestureRecognizer) {
            let at = g.location(in: g.view)
            let by = g.translation(in: g.view)
            if blocked {
                if g.state != .began && g.state != .changed { blocked = false }
                return
            }
            switch g.state {
            case .began:
                // 识别出拖动时手指已经走了一小段，从落点算起
                held = host.grab(host.stage.toMap(CGPoint(x: at.x - by.x, y: at.y - by.y)))
                if held { host.drag(host.stage.toMap(at)) }
            case .changed:
                if held { host.drag(host.stage.toMap(at)) } else { host.stage.pan(by) }
            case .ended:
                if held { host.drop(host.stage.toMap(at)) }
                held = false
            default:
                if held { host.stage.clear() }
                held = false
            }
            if !held { g.setTranslation(.zero, in: g.view) }
        }

        private func second(_ g: UIGestureRecognizer) {
            guard g.state == .began, held else { return }
            host.stage.clear()
            held = false
            blocked = true
        }

        @objc func panned(_ g: UIPanGestureRecognizer) {
            second(g)
            host.stage.pan(g.translation(in: g.view))
            g.setTranslation(.zero, in: g.view)
        }

        @objc func pinched(_ g: UIPinchGestureRecognizer) {
            second(g)
            if g.state == .changed { host.stage.zoom(g.scale, g.location(in: g.view)) }
            g.scale = 1
        }

        nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

// MARK: - 画布

struct MapCanvasView: View {
    let state: MapState
    @ObservedObject var stage: MapStage
    let theme: D101Theme
    let label: String
    /// 不按玩家视角：没探索的地方只蒙一层，仍看得见内容
    var all = false
    var look: (MapToken) -> TokenLook = { _ in TokenLook(color: .blue) }
    var grab: (CGPoint) -> Bool = { _ in false }
    var drag: (CGPoint) -> Void = { _ in }
    var drop: (CGPoint) -> Void = { _ in }

    @StateObject private var sheet = TileSheet()

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let painter = MapPainter(state: state, stage: stage, theme: theme, all: all, look: look, picture: sheet.image)
                painter.draw(ctx, size)
            }
            .overlay(MapTouch(stage: stage, grab: grab, drag: drag, drop: drop))
            .onAppear { stage.resized(geo.size, state.map) }
            .onChange(of: geo.size) { size in stage.resized(size, state.map) }
            .onChange(of: state.map.id) { _ in stage.fit(geo.size, state.map) }
            .onChange(of: [state.map.width, state.map.height]) { _ in stage.fit(geo.size, state.map) }
            .onChange(of: stage.auto) { on in if on { stage.fit(geo.size, state.map) } }
        }
        .clipped()
        .task(id: TileSheet.Key(state)) { await sheet.update(state) }
        .accessibilityElement()
        .accessibilityLabel(label)
    }
}

@MainActor
private struct MapPainter {
    let state: MapState
    let stage: MapStage
    let theme: D101Theme
    let all: Bool
    let look: (MapToken) -> TokenLook
    let picture: UIImage?

    private var k: CGFloat { stage.scale }

    private func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: stage.origin.x + x * k, y: stage.origin.y + y * k)
    }
    private func rect(_ c: Cell, _ side: Int = 1) -> CGRect {
        CGRect(origin: at(CGFloat(c.x), CGFloat(c.y)), size: CGSize(width: CGFloat(side) * k, height: CGFloat(side) * k))
    }
    private func center(_ c: Cell) -> CGPoint { at(CGFloat(c.x) + 0.5, CGFloat(c.y) + 0.5) }

    private func line(_ ctx: GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ color: Color, _ width: CGFloat, dash: [CGFloat] = []) {
        var p = Path()
        p.move(to: a)
        p.addLine(to: b)
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: dash.isEmpty ? .round : .butt, dash: dash))
    }

    private func sign(_ ctx: GraphicsContext, _ text: String, _ mid: CGPoint, _ color: Color, size: CGFloat = 12, inside width: CGFloat? = nil) {
        let t = ctx.resolve(Text(text).font(.system(size: size)).foregroundColor(color))
        let s = t.measure(in: CGSize(width: 1000, height: 100))
        var c = mid
        if let width {
            let half = s.width / 2 + 6
            c.x = half * 2 > width ? width / 2 : min(width - half, max(half, c.x))
        }
        let back = CGRect(x: c.x - s.width / 2 - 4, y: c.y - s.height / 2 - 1, width: s.width + 8, height: s.height + 2)
        ctx.fill(Path(roundedRect: back, cornerRadius: 4), with: .color(theme.cardBg.opacity(0.88)))
        ctx.draw(t, at: c)
    }

    /// 同一行相邻的格子合成一条画，几千格时才不卡
    private func fill(_ ctx: GraphicsContext, _ color: Color, _ has: (Int) -> Bool) {
        let w = state.map.width
        var path = Path()
        for y in 0..<state.map.height {
            var from = -1
            for x in 0...w {
                let on = x < w && has(y * w + x)
                if on && from < 0 { from = x }
                if !on && from >= 0 {
                    path.addRect(CGRect(origin: at(CGFloat(from), CGFloat(y)), size: CGSize(width: CGFloat(x - from) * k, height: k)))
                    from = -1
                }
            }
        }
        if !path.isEmpty { ctx.fill(path, with: .color(color)) }
    }

    func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        guard k > 0, state.map.width > 0 else { return }
        ground(ctx)
        walls(ctx)
        fog(ctx)
        marks(ctx)
        // 物件垫在下面，免得盖住同一格的人
        for t in state.tokens where t.prop != nil { token(ctx, t) }
        for t in state.tokens where t.prop == nil { token(ctx, t) }
        for t in state.tokens where stage.selected == t.id || k >= 30 {
            let r = rect(t.at, t.side)
            sign(ctx, t.name, CGPoint(x: r.midX, y: r.maxY + 7), .primary, size: 11)
        }
        route(ctx, size)
    }

    private func ground(_ ctx: GraphicsContext) {
        let m = state.map
        let whole = CGRect(origin: stage.origin, size: CGSize(width: CGFloat(m.width) * k, height: CGFloat(m.height) * k))
        ctx.fill(Path(whole), with: .color(theme.cardBg))
        if let picture { ctx.draw(Image(uiImage: picture), in: whole) }
        let pictured = !state.tiles.isEmpty
        var grid = Path()
        for x in 0...m.width {
            grid.move(to: at(CGFloat(x), 0))
            grid.addLine(to: at(CGFloat(x), CGFloat(m.height)))
        }
        for y in 0...m.height {
            grid.move(to: at(0, CGFloat(y)))
            grid.addLine(to: at(CGFloat(m.width), CGFloat(y)))
        }
        ctx.stroke(grid, with: .color(theme.border.opacity(pictured ? 0.6 : 0.9)), lineWidth: 1)
        var cells: [UInt8] = []
        for r in m.rows { cells.append(contentsOf: Array(r.utf8)) }
        guard cells.count == m.width * m.height else { return }
        fill(ctx, Color.primary.opacity(pictured ? 0.12 : 0.55)) { cells[$0] == BattleMap.solid }
        fill(ctx, Color.orange.opacity(pictured ? 0.18 : 0.28)) { cells[$0] == BattleMap.rough }
        for i in cells.indices where cells[i] == BattleMap.obstacle {
            let r = rect(Cell(i % m.width, i / m.width)).insetBy(dx: k * 0.15, dy: k * 0.15)
            ctx.fill(Path(roundedRect: r, cornerRadius: k * 0.12), with: .color(theme.subtleText.opacity(pictured ? 0.3 : 0.5)))
        }
    }

    private func walls(_ ctx: GraphicsContext) {
        let thick = min(6, max(2, k * 0.12))
        for e in state.map.edges {
            let a = at(CGFloat(e.x), CGFloat(e.y))
            let b = e.side == "n" ? CGPoint(x: a.x + k, y: a.y) : CGPoint(x: a.x, y: a.y + k)
            let color: Color = e.secret ? .red : .orange
            let dots: [CGFloat] = e.secret ? [thick, thick] : []
            switch e.kind {
            case .wall:
                line(ctx, a, b, .primary, thick)
            case .window:
                line(ctx, a, b, .blue, thick, dash: [k * 0.2, k * 0.1])
            case .door:
                if e.open {
                    // 开着的门画成向一侧转开
                    let to = e.side == "n" ? CGPoint(x: a.x + k * 0.35, y: a.y + k * 0.75) : CGPoint(x: a.x + k * 0.75, y: a.y + k * 0.35)
                    line(ctx, a, to, color, thick * 1.4, dash: dots)
                } else {
                    line(ctx, a, b, color, thick * 1.6, dash: dots)
                }
            }
        }
    }

    /// 没探索的地方对玩家全黑，对 KP 半透明；探索过但现在看不见的略暗
    private func fog(_ ctx: GraphicsContext) {
        let m = state.map
        let known = CellSet.flags(state.explored, m.width, m.height)
        let seen = CellSet.flags(state.visible, m.width, m.height)
        let shade = Color(red: 0.05, green: 0.05, blue: 0.06)
        fill(ctx, shade.opacity(all ? 0.5 : 0.92)) { !known[$0] }
        fill(ctx, shade.opacity(all ? 0.16 : 0.35)) { known[$0] && !seen[$0] }
    }

    private func marks(_ ctx: GraphicsContext) {
        // 太小时不写字，免得糊成一片
        if k >= 18 {
            for l in state.map.labels { sign(ctx, l.text, center(Cell(l.x, l.y)), l.secret ? .red : .primary) }
            for a in state.map.areas {
                guard let (p, q) = try? BattleMap.box(a) else { continue }
                let top = at(CGFloat(p.x + q.x + 1) / 2, CGFloat(p.y))
                sign(ctx, a.name, CGPoint(x: top.x, y: top.y + 9), theme.subtleText)
            }
        }
        for c in stage.highlight { ctx.fill(Path(rect(c)), with: .color(Color.red.opacity(0.3))) }
        if let (a, b) = stage.box {
            let (p, q) = BattleMap.corners(a, b)
            let r = rect(p).union(rect(q))
            ctx.fill(Path(r), with: .color(theme.accent.opacity(0.25)))
            ctx.stroke(Path(r), with: .color(theme.accent), lineWidth: 2)
        }
    }

    private func token(_ outer: GraphicsContext, _ t: MapToken) {
        let how = look(t)
        let r = rect(t.at, t.side)
        let mid = CGPoint(x: r.midX, y: r.midY)
        let radius = r.width / 2 * 0.86
        let pen = max(1.5, r.width * 0.09)
        func circle(_ n: CGFloat) -> Path { Path(ellipseIn: CGRect(x: mid.x - n, y: mid.y - n, width: n * 2, height: n * 2)) }

        /// 物件画成方块，和人物一眼分得开
        func shape(_ n: CGFloat) -> Path {
            if t.prop == nil { return circle(n) }
            return Path(roundedRect: CGRect(x: mid.x - n, y: mid.y - n, width: n * 2, height: n * 2), cornerRadius: n * 0.25)
        }

        var ctx = outer
        ctx.opacity = t.hidden ? 0.5 : (how.down ? 0.55 : 1)
        if how.current {
            ctx.fill(circle(radius * 1.18), with: .color(Color.orange.opacity(0.35)))
            ctx.stroke(circle(radius * 1.18), with: .color(.orange), lineWidth: pen * 0.7)
        }
        ctx.fill(shape(radius), with: .color(theme.cardBg.opacity(t.prop?.block == .clear ? 0.7 : 1)))
        if let face = how.face {
            var round = ctx
            round.clip(to: circle(radius))
            round.draw(Image(uiImage: face), in: CGRect(x: mid.x - radius, y: mid.y - radius, width: radius * 2, height: radius * 2))
        } else {
            ctx.draw(Text(String(t.name.prefix(1))).font(.system(size: radius, weight: .semibold)).foregroundColor(how.color), at: mid)
        }
        ctx.stroke(shape(radius), with: .color(how.color), style: StrokeStyle(lineWidth: pen, dash: t.hidden ? [pen * 2, pen * 2] : []))
        // 带着光源的加一圈虚线
        if let n = t.light, n > 0 {
            ctx.stroke(circle(radius * 1.12), with: .color(.orange), style: StrokeStyle(lineWidth: 2, dash: [2, 3]))
        }
        if how.down {
            let d = radius * 0.6
            line(ctx, CGPoint(x: mid.x - d, y: mid.y - d), CGPoint(x: mid.x + d, y: mid.y + d), .red, pen)
            line(ctx, CGPoint(x: mid.x + d, y: mid.y - d), CGPoint(x: mid.x - d, y: mid.y + d), .red, pen)
        }
        if let life = how.life {
            let h = max(2, r.height * 0.12)
            let bar = CGRect(x: r.minX + r.width * 0.1, y: r.maxY - h, width: r.width * 0.8, height: h)
            ctx.fill(Path(bar), with: .color(Color.black.opacity(0.5)))
            let part = CGRect(x: bar.minX, y: bar.minY, width: bar.width * CGFloat(min(1, max(0, life))), height: h)
            ctx.fill(Path(part), with: .color(life > 0.5 ? .green : .red))
        }
        if stage.selected == t.id {
            outer.stroke(Path(r), with: .color(theme.accent), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        }
    }

    private func route(_ ctx: GraphicsContext, _ size: CGSize) {
        if let r = stage.route {
            let color: Color = r.good ? theme.accent : .red
            var last = center(r.from)
            for c in r.cells {
                let next = center(c)
                line(ctx, last, next, color, 4)
                last = next
            }
            ctx.fill(Path(ellipseIn: CGRect(x: last.x - 6, y: last.y - 6, width: 12, height: 12)), with: .color(color))
            // 说明写在手指上方，不被挡住
            sign(ctx, r.text, CGPoint(x: last.x, y: max(14, last.y - 44)), color, size: 13, inside: size.width)
        }
        if let p = stage.ping {
            let mid = center(p.cell)
            let base = max(k, 24) * 0.6
            for n in [base, base * 2] {
                ctx.stroke(Path(ellipseIn: CGRect(x: mid.x - n, y: mid.y - n, width: n * 2, height: n * 2)), with: .color(.red), lineWidth: 3)
            }
            sign(ctx, p.name, CGPoint(x: mid.x, y: mid.y - base * 2 - 10), .red)
        }
    }
}
