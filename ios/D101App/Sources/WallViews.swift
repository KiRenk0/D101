import SwiftUI
import D101Core

/// 卡片大小。画布以这个单位计，缩放为 1 时一个单位等于 1 点。
private let cardSize = CGSize(width: 190, height: 120)

private func cardRect(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(origin: CGPoint(x: x, y: y), size: cardSize) }
private func cardRect(_ p: WallPin) -> CGRect { cardRect(CGFloat(p.x), CGFloat(p.y)) }

private func kindName(_ k: PinKind) -> String {
    switch k {
    case .clue: return "线索"
    case .handout: return "手书"
    case .person: return "人物"
    case .place: return "地点"
    case .note: return "便签"
    }
}

/// 线索墙的缩放位置和正在进行的拖动。
@MainActor
final class WallStage: ZoomStage {
    /// 正在拖动的卡和它的临时位置
    @Published var moving: (id: String, at: CGPoint)?
    /// 正在拉出的连线
    @Published var linking: (from: String, to: CGPoint)?

    init() { super.init(least: 0.1, most: 3) }

    override func clear() {
        moving = nil
        linking = nil
    }

    func fit(_ size: CGSize, _ pins: [WallPin]) {
        guard let first = pins.first, size.width > 0, size.height > 0 else { return }
        var box = cardRect(first)
        for p in pins { box = box.union(cardRect(p)) }
        box = box.insetBy(dx: -16, dy: -16)
        scale = min(size.width / box.width, size.height / box.height, 1.1)
        origin = CGPoint(x: size.width / 2 - box.midX * scale, y: size.height / 2 - box.midY * scale)
        auto = true
    }
}

private enum WallDialog: Identifiable {
    case write(Posted<WallPin>?)
    case link(String, String)
    case editLink(Posted<WallLink>)

    var id: String {
        switch self {
        case .write(let p): return "write:\(p?.value.id ?? "")"
        case .link(let a, let b): return "link:\(a):\(b)"
        case .editLink(let l): return "line:\(l.value.id)"
        }
    }
}

/// 一个可以钉上去的来源。
private struct WallSource: Identifiable {
    let id: String
    let label: String
    let msg: WallMsg
    let vis: D101Core.Visibility
}

/// 线索墙，全队共用。每个人只看到自己该看到的卡。
struct WallScreen: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let table: GameTable
    /// 局面每次变化都会递增，靠它刷新
    let version: Int

    @StateObject private var stage = WallStage()
    @State private var mode = "move"
    @State private var grabbed = CGPoint.zero
    @State private var wide = false
    @State private var dialog: WallDialog?
    @State private var images: [String: UIImage] = [:]
    @State private var failed = ""

    private var theme: D101Theme { D101Theme.palette(for: app.prefs.theme, scheme: scheme) }
    private var state: GameState { table.view.state }
    private var pins: [Posted<WallPin>] { state.pins }
    private var me: String { table.isKp ? Seat.kp : (table.mine.first ?? "") }
    /// 几名玩家共用屏幕时，私人内容不直接显示
    private var shared: Bool { !table.isKp && table.mine.count > 1 }

    private func label(_ p: WallPin) -> String {
        if shared, let vis = pins.first(where: { $0.value.id == p.id })?.vis, vis != .public { return "私人内容" }
        if !p.title.isEmpty { return p.title }
        return p.text.count > 14 ? "\(p.text.prefix(14))…" : p.text
    }

    /// 私密的卡由能看到它们的那个本机座位来操作。
    private func seat(for vis: [D101Core.Visibility]) -> String {
        if table.isKp { return Seat.kp }
        return table.mine.first { id in vis.allSatisfy { $0.canSee(id) } } ?? me
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !table.isSpectator { header }
                if pins.isEmpty { empty } else { board }
            }
            .background(theme.paperBg)
            .navigationTitle("线索墙")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if !stage.auto { Button("看全图") { stage.auto = true } }
                }
            }
        }
        .onAppear { loadImages() }
        .onChange(of: version) { _ in loadImages() }
        .sheet(item: $dialog) { d in
            switch d {
            case .write(let old): NoteForm(old: old, isKp: table.isKp) { title, text, secret in try await write(old, title, text, secret) }
            case .link(let a, let b): LinkForm(old: nil, save: { text in try await link(a, b, text) }, remove: nil)
            case .editLink(let l): editLink(l)
            }
        }
        .alert("没有成功", isPresented: Binding(get: { !failed.isEmpty }, set: { if !$0 { failed = "" } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(failed)
        }
    }

    private var empty: some View {
        VStack {
            Spacer()
            Text("线索墙还是空的。把线索、人物和便签钉上来，连上线，写下你们的推理。")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(24)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        VStack(spacing: 8) {
            if !pins.isEmpty {
                Picker("操作", selection: $mode) {
                    Text("移动").tag("move")
                    Text("连线").tag("link")
                }
                .pickerStyle(.segmented)
            }
            HStack(spacing: 8) {
                Button { dialog = .write(nil) } label: { Label("写便签", systemImage: "square.and.pencil") }
                let all = sources
                if !all.isEmpty {
                    Menu {
                        ForEach(all) { s in Button(s.label) { pinUp(s) } }
                    } label: {
                        Label("钉上…", systemImage: "pin")
                    }
                }
                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var hint: String {
        if table.isSpectator { return "双指缩放，拖动可以平移" }
        return mode == "link" ? "从一张卡拖到另一张，把它们连起来" : "拖动卡片移动。双指缩放，拖空白处平移"
    }

    @ViewBuilder
    private var board: some View {
        WallCanvas(cards: pins.map { card($0) }, links: state.links.map(\.value), pins: pins.map(\.value), stage: stage, theme: theme, grab: { grab($0) }, drag: { drag($0) }, drop: { drop($0) }, sized: { wide = $0.width >= 600 })
        Text(hint)
            .font(.caption)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 6)
        if !table.isSpectator { tools }
    }

    /// 除了在画布上点选，也可以从列表里选；读屏时用这一行。
    private var tools: some View {
        let chosen = pins.first { $0.value.id == stage.selected }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(pins, id: \.value.id) { p in
                        Button("\(kindName(p.value.kind)) · \(label(p.value))") { stage.selected = p.value.id }
                    }
                } label: {
                    Label(chosen.map { label($0.value) } ?? "选择卡片", systemImage: "rectangle.stack")
                }
                if let chosen { actions(chosen) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func actions(_ p: Posted<WallPin>) -> some View {
        let linked = state.links.filter { $0.value.touches(p.value.id) }
        let others = pins.filter { o in o.value.id != p.value.id && !linked.contains { $0.value.touches(o.value.id) } }
        if !p.value.kind.linked { Button("编辑") { dialog = .write(p) } }
        Button("拿下来") {
            attempt { try await table.wall(seatId: seat(for: [p.vis]), WallMsg(action: "remove", id: p.value.id)) }
        }
        if !others.isEmpty {
            Menu("连到…") {
                ForEach(others, id: \.value.id) { o in Button(label(o.value)) { dialog = .link(p.value.id, o.value.id) } }
            }
        }
        ForEach(linked, id: \.value.id) { l in
            Button("与“\(otherEnd(l.value, p.value.id))”的连线") { dialog = .editLink(l) }
        }
    }

    private func otherEnd(_ l: WallLink, _ id: String) -> String {
        let other = l.from == id ? l.to : l.from
        return pins.first { $0.value.id == other }.map { label($0.value) } ?? ""
    }

    // MARK: 数据

    private var sources: [WallSource] {
        let s = state
        let had = Set(s.pins.compactMap(\.value.ref))
        let names = Set(s.pins.map(\.value.title))
        var out: [WallSource] = []
        for e in s.clues {
            guard case .clue(let c) = e.kind, !had.contains(c.clueId) else { continue }
            out.append(WallSource(id: "clue:\(c.clueId)", label: sourceLabel("线索", c.title, e.vis), msg: WallMsg(action: "pin", kind: .clue, ref: c.clueId), vis: e.vis))
        }
        for h in s.handoutList where !had.contains(h.body.handoutId) {
            out.append(WallSource(id: "handout:\(h.body.handoutId)", label: sourceLabel("手书", h.body.title, h.event.vis), msg: WallMsg(action: "pin", kind: .handout, ref: h.body.handoutId), vis: h.event.vis))
        }
        let world = WorldDirectory.build(visibleState: shared ? table.publicView().state : s, notes: table.worldNotes).filter { !$0.custom && !names.contains($0.name) }
        for w in world.prefix(60) {
            let person = w.kind == "npc"
            out.append(WallSource(id: "world:\(w.id)", label: "\(person ? "人物" : "地点") · \(w.name)", msg: WallMsg(action: "pin", kind: person ? PinKind.person : PinKind.place, title: w.name), vis: .public))
        }
        return out
    }

    /// 共用屏幕时不露出私人线索和手书的标题。
    private func sourceLabel(_ kind: String, _ title: String, _ vis: D101Core.Visibility) -> String {
        guard shared, case .seats(let list) = vis else { return "\(kind) · \(title)" }
        return "私人\(kind)（只给 \(list.map { state.seat($0)?.displayName ?? $0 }.joined(separator: "、"))）"
    }

    private func card(_ p: Posted<WallPin>) -> WallCard {
        let s = state
        let pin = p.value
        let hide = shared && p.vis != .public
        var mark = ""
        switch p.vis {
        case .public: break
        case .kp: mark = " · 仅 KP"
        case .seats(let list): mark = " · 仅 \(list.map { s.seat($0)?.displayName ?? $0 }.joined(separator: "、"))"
        }
        var text = pin.text
        if pin.kind == .clue { text = s.clueList.first { $0.clueId == pin.ref }?.text ?? "" }
        if pin.kind == .handout { text = s.handoutList.first { $0.body.handoutId == pin.ref }?.body.caption ?? "" }
        if hide { text = "请在对话中由本人查看" }
        return WallCard(id: pin.id, kind: pin.kind, title: hide ? "私人内容" : pin.title, text: text, at: CGPoint(x: CGFloat(pin.x), y: CGFloat(pin.y)), image: hide ? nil : pin.ref.flatMap { images[$0] }, mark: mark)
    }

    /// 图片只解码一次。
    private func loadImages() {
        let s = state
        for p in s.pins where p.value.kind == .handout {
            guard let ref = p.value.ref, images[ref] == nil else { continue }
            guard let h = s.handoutList.first(where: { $0.body.handoutId == ref }), let img = decodeDataUrlImage(h.body.image) else { continue }
            images[ref] = img
        }
    }

    private func attempt(_ run: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await run() } catch { failed = (error as? CocError)?.message ?? error.localizedDescription }
        }
    }

    /// 从左上角起找一块没被占的位置。手机上排窄一些，免得缩得太小。
    private func spot() -> (x: Int, y: Int) {
        let columns = wide ? 6 : 2
        for i in 0..<1000 {
            let x = i % columns * 220 + 20
            let y = i / columns * 150 + 20
            if y > Desk.wallHeight - 150 { break }
            let r = cardRect(CGFloat(x), CGFloat(y))
            if !pins.contains(where: { r.intersects(cardRect($0.value)) }) { return (x, y) }
        }
        return (20, 20)
    }

    // MARK: 操作

    private func pinUp(_ s: WallSource) {
        var m = s.msg
        let at = spot()
        m.x = at.x
        m.y = at.y
        let msg = m
        attempt { try await table.wall(seatId: seat(for: [s.vis]), msg) }
    }

    private func write(_ old: Posted<WallPin>?, _ title: String, _ text: String, _ secret: Bool) async throws {
        if let old {
            try await table.wall(seatId: seat(for: [old.vis]), WallMsg(action: "edit", id: old.value.id, title: title, text: text))
            return
        }
        let at = spot()
        try await table.wall(seatId: me, WallMsg(action: "pin", kind: .note, title: title, text: text, x: at.x, y: at.y, secret: secret))
    }

    private func link(_ from: String, _ to: String, _ text: String) async throws {
        // 一端是私密的，就由看得见两端的座位来连
        let vis = pins.filter { $0.value.id == from || $0.value.id == to }.map(\.vis)
        try await table.wall(seatId: seat(for: vis), WallMsg(action: "link", text: text, from: from, to: to))
    }

    private func editLink(_ l: Posted<WallLink>) -> LinkForm {
        let who = seat(for: [l.vis])
        return LinkForm(
            old: l.value.text,
            save: { text in try await table.wall(seatId: who, WallMsg(action: "edit", id: l.value.id, text: text)) },
            remove: { try await table.wall(seatId: who, WallMsg(action: "remove", id: l.value.id)) }
        )
    }

    // MARK: 拖动

    private func pin(at p: CGPoint) -> WallPin? { pins.last { cardRect($0.value).contains(p) }?.value }

    private func grab(_ p: CGPoint) -> Bool {
        let c = pin(at: p)
        stage.selected = c?.id
        guard let c, !table.isSpectator else { return false }
        grabbed = CGPoint(x: p.x - CGFloat(c.x), y: p.y - CGFloat(c.y))
        if mode == "link" {
            stage.linking = (from: c.id, to: p)
        } else {
            stage.moving = (id: c.id, at: CGPoint(x: CGFloat(c.x), y: CGFloat(c.y)))
        }
        return true
    }

    private func drag(_ p: CGPoint) {
        if let m = stage.moving {
            let x = min(CGFloat(Desk.wallWidth), max(0, p.x - grabbed.x))
            let y = min(CGFloat(Desk.wallHeight), max(0, p.y - grabbed.y))
            stage.moving = (id: m.id, at: CGPoint(x: x, y: y))
        }
        if let l = stage.linking { stage.linking = (from: l.from, to: p) }
    }

    private func drop(_ p: CGPoint) {
        if let l = stage.linking {
            stage.linking = nil
            if let to = pin(at: p), to.id != l.from { dialog = .link(l.from, to.id) }
        }
        guard let m = stage.moving else { return }
        let x = Int(m.at.x.rounded())
        let y = Int(m.at.y.rounded())
        guard let old = pins.first(where: { $0.value.id == m.id }), old.value.x != x || old.value.y != y else {
            stage.moving = nil
            return
        }
        attempt {
            // 写好之前停在松手的地方，不来回跳
            defer { if stage.moving?.id == m.id { stage.moving = nil } }
            try await table.wall(seatId: seat(for: [old.vis]), WallMsg(action: "move", id: m.id, x: x, y: y))
        }
    }
}

// MARK: - 填写

private struct NoteForm: View {
    let old: Posted<WallPin>?
    let isKp: Bool
    let save: @MainActor (String, String, Bool) async throws -> Void
    @State private var title: String
    @State private var text: String
    @State private var secret = false

    init(old: Posted<WallPin>?, isKp: Bool, save: @escaping @MainActor (String, String, Bool) async throws -> Void) {
        self.old = old
        self.isKp = isKp
        self.save = save
        _title = State(initialValue: old?.value.title ?? "")
        _text = State(initialValue: old?.value.text ?? "")
    }

    var body: some View {
        DeskForm(title: old == nil ? "写便签" : "编辑", ok: old == nil ? "钉上去" : "保存", submit: { try await save(title, text, secret) }) {
            Section {
                TextField("标题（可以不填）", text: $title)
                TextField("例如：管家说他整晚没出门，可鞋上有新泥", text: $text, axis: .vertical).lineLimit(3...8)
                if old == nil { Toggle(isKp ? "只有我能看到" : "只有我和 KP 能看到", isOn: $secret) }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct LinkForm: View {
    @Environment(\.dismiss) private var dismiss
    let old: String?
    let save: @MainActor (String) async throws -> Void
    let remove: (@MainActor () async throws -> Void)?
    @State private var text: String
    @State private var failed = ""

    init(old: String?, save: @escaping @MainActor (String) async throws -> Void, remove: (@MainActor () async throws -> Void)?) {
        self.old = old
        self.save = save
        self.remove = remove
        _text = State(initialValue: old ?? "")
    }

    var body: some View {
        DeskForm(title: "连线", ok: old == nil ? "连起来" : "保存", submit: { try await save(text) }) {
            Section {
                TextField("例如：笔迹相同", text: $text, axis: .vertical).lineLimit(1...4)
            } header: {
                Text("你们的推理（可以不填）")
            } footer: {
                if !failed.isEmpty { Text(failed).foregroundColor(.red) }
            }
            if let remove {
                Section {
                    Button("去掉这条线", role: .destructive) {
                        Task { @MainActor in
                            do {
                                try await remove()
                                dismiss()
                            } catch { failed = (error as? CocError)?.message ?? error.localizedDescription }
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 画布

/// 一张卡的样子。mark 为只给部分人看时的提示。
private struct WallCard: Identifiable {
    let id: String
    let kind: PinKind
    let title: String
    let text: String
    let at: CGPoint
    let image: UIImage?
    let mark: String
}

private struct WallCanvas: View {
    let cards: [WallCard]
    let links: [WallLink]
    let pins: [WallPin]
    @ObservedObject var stage: WallStage
    let theme: D101Theme
    let grab: (CGPoint) -> Bool
    let drag: (CGPoint) -> Void
    let drop: (CGPoint) -> Void
    let sized: (CGSize) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, _ in
                let painter = WallPainter(cards: cards, links: links, stage: stage, theme: theme)
                painter.draw(ctx)
            }
            .overlay(MapTouch(stage: stage, grab: grab, drag: drag, drop: drop))
            .onAppear {
                sized(geo.size)
                stage.fit(geo.size, pins)
            }
            .onChange(of: geo.size) { size in
                sized(size)
                if stage.auto { stage.fit(size, pins) }
            }
            // 新钉的卡要看得见；用户自己缩放过之后不再打断
            .onChange(of: pins.count) { _ in if stage.auto { stage.fit(geo.size, pins) } }
            .onChange(of: stage.auto) { on in if on { stage.fit(geo.size, pins) } }
        }
        .clipped()
        .accessibilityElement()
        .accessibilityLabel("线索墙画布")
    }
}

@MainActor
private struct WallPainter {
    let cards: [WallCard]
    let links: [WallLink]
    let stage: WallStage
    let theme: D101Theme

    private func rect(_ c: WallCard) -> CGRect {
        if let m = stage.moving, m.id == c.id { return cardRect(m.at.x, m.at.y) }
        return cardRect(c.at.x, c.at.y)
    }

    private func center(_ id: String) -> CGPoint? {
        guard let c = cards.first(where: { $0.id == id }) else { return nil }
        let r = rect(c)
        return CGPoint(x: r.midX, y: r.midY)
    }

    private func color(_ k: PinKind) -> Color {
        switch k {
        case .clue: return .orange
        case .handout: return theme.accent
        case .person: return .green
        case .place: return theme.subtleText
        case .note: return theme.border
        }
    }

    private func line(_ ctx: GraphicsContext, _ a: CGPoint, _ b: CGPoint, dash: [CGFloat] = []) {
        var p = Path()
        p.move(to: a)
        p.addLine(to: b)
        ctx.stroke(p, with: .color(.red), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: dash))
    }

    func draw(_ outer: GraphicsContext) {
        guard stage.scale > 0 else { return }
        var ctx = outer
        ctx.translateBy(x: stage.origin.x, y: stage.origin.y)
        ctx.scaleBy(x: stage.scale, y: stage.scale)
        for l in links {
            if let a = center(l.from), let b = center(l.to) { line(ctx, a, b) }
        }
        if let k = stage.linking, let a = center(k.from) { line(ctx, a, k.to, dash: [8, 6]) }
        for c in cards { card(ctx, c) }
        // 推理写在卡片之上，两张卡靠得近时也看得见
        for l in links where !l.text.isEmpty {
            guard let a = center(l.from), let b = center(l.to) else { continue }
            sign(ctx, l.text.count > 24 ? "\(l.text.prefix(24))…" : l.text, CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
        }
    }

    private func sign(_ ctx: GraphicsContext, _ text: String, _ mid: CGPoint) {
        let t = ctx.resolve(Text(text).font(.system(size: 12)).foregroundColor(.red))
        let s = t.measure(in: CGSize(width: 1000, height: 40))
        let back = CGRect(x: mid.x - s.width / 2 - 5, y: mid.y - s.height / 2 - 2, width: s.width + 10, height: s.height + 4)
        ctx.fill(Path(roundedRect: back, cornerRadius: 4), with: .color(theme.cardBg.opacity(0.92)))
        ctx.draw(t, at: mid)
    }

    /// 在给定高度内写字，放不下时以省略号结尾。返回用掉的高度。
    private func write(_ ctx: GraphicsContext, _ text: String, _ size: CGFloat, _ color: Color, bold: Bool, _ box: CGRect) -> CGFloat {
        let t = ctx.resolve(Text(text).font(.system(size: size, weight: bold ? .semibold : .regular)).foregroundColor(color))
        let need = min(box.height, t.measure(in: box.size).height)
        ctx.draw(t, in: CGRect(x: box.minX, y: box.minY, width: box.width, height: need))
        return need
    }

    private func card(_ ctx: GraphicsContext, _ c: WallCard) {
        let r = rect(c)
        let shape = Path(roundedRect: r, cornerRadius: 6)
        let selected = stage.selected == c.id
        ctx.fill(shape, with: .color(theme.cardBg))
        if c.kind == .note { ctx.fill(shape, with: .color(theme.accent.opacity(0.16))) }
        ctx.stroke(shape, with: .color(selected ? theme.accent : theme.border), lineWidth: selected ? 3 : 1)
        ctx.fill(Path(roundedRect: CGRect(x: r.minX, y: r.minY, width: 5, height: r.height), cornerRadius: 2), with: .color(color(c.kind)))

        let left = r.minX + 13
        let width = r.width - 22
        var y = r.minY + 7
        y += write(ctx, kindName(c.kind) + c.mark, 10.5, theme.subtleText, bold: false, CGRect(x: left, y: y, width: width, height: 14)) + 1
        if !c.title.isEmpty {
            y += write(ctx, c.title, 13.5, .primary, bold: true, CGRect(x: left, y: y, width: width, height: 34)) + 2
        }
        let room = r.maxY - 8 - y
        if room < 14 { return }
        if let img = c.image, img.size.width > 0, img.size.height > 0 {
            let k = min(width / img.size.width, room / img.size.height)
            ctx.draw(Image(uiImage: img), in: CGRect(x: left, y: y, width: img.size.width * k, height: img.size.height * k))
        } else if !c.text.isEmpty {
            _ = write(ctx, c.text, 12, .primary, bold: false, CGRect(x: left, y: y, width: width, height: room))
        }
    }
}
