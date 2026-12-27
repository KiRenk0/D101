import AVFoundation
import Combine
import D101Core
import SwiftUI
import UniformTypeIdentifiers

/// 朗读、环境声和口述共用的系统声音设置。
enum AudioRoute {
    /// 静音开关打开时也能听到，并与别的 App 的声音同时播放
    static func play() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    static func record() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers, .allowBluetooth])
        try session.setActive(true)
    }
}

// MARK: - 朗读

/// 用系统自带的语音朗读。
@MainActor
final class Voice {
    static let shared = Voice()
    private let synth = AVSpeechSynthesizer()

    /// 系统里的中文语音
    static func all() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh") }
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let place: String
        switch v.language {
        case "zh-TW": place = "台湾"
        case "zh-HK": place = "粤语"
        default: place = "普通话"
        }
        return "\(v.name)（\(place)\(v.quality == .default ? "" : "，高音质")）"
    }

    func say(_ line: SpeechLine, _ prefs: Prefs) {
        AudioRoute.play()
        let picked = Self.all().first { $0.identifier == prefs.readVoice || $0.name == prefs.readVoice }
        let voice = picked ?? AVSpeechSynthesisVoice(language: "zh-CN")
        let rate = AVSpeechUtteranceDefaultSpeechRate + Float(min(5, max(-5, prefs.readRate))) * 0.04
        // 与 Windows 的语音一致：10 是原声的三分之四，-10 是四分之三
        let pitch = Float(pow(4.0 / 3.0, Double(D101Core.Speech.pitch(line.role)) / 10))
        for part in D101Core.Speech.split(line.text) {
            let u = AVSpeechUtterance(string: part)
            u.voice = voice
            u.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
            u.pitchMultiplier = min(2, max(0.5, pitch))
            u.volume = Float(min(100, max(0, prefs.readVolume))) / 100
            synth.speak(u)
        }
    }

    /// 立刻停下，后面排着的也不再读。
    func stop() {
        synth.stopSpeaking(at: .immediate)
    }
}

/// 跟着记录朗读新出现的内容，并记下从哪里开始算新的。
@MainActor
final class LogReader {
    /// 打开时已有的最后一条；还没有拿到记录时为空
    private(set) var opening: Int?
    private var last = 0
    private var holder: String?
    /// 已经滚过的骰子
    private var rolled = Set<String>()

    /// - Parameters:
    ///   - live: 记录已经到齐。加入别人的房间时，要等房主发来以前的记录
    ///   - listening: 正在口述，这时不出声，免得又被录进去
    func update(_ table: GameTable, live: Bool, listening: Bool, prefs: Prefs, stopDictation: () -> Void) {
        let state = table.view.state
        let held = table.holder
        guard opening != nil else {
            if live {
                opening = state.lastSeq
                last = state.lastSeq
                holder = held
            }
            return
        }
        if state.lastSeq == last && held == holder { return }
        let fresh = table.view.log.filter { $0.seq > last }
        last = max(last, state.lastSeq)
        // 安全牌、撤回和有人喊“等等”都要立刻安静下来
        let holding = held != nil && held != holder
        holder = held
        if fresh.contains(where: { e in
            if case .safety(let k) = e.kind { return k != .resume }
            return false
        }) {
            // 不论谁按的安全牌，连同这一批收到的旁白一起静音。
            Voice.shared.stop()
            Ambient.shared.stop()
            stopDictation()
            return
        }
        let quiet = fresh.lastIndex { $0.isRetract }
        if quiet != nil || holding { Voice.shared.stop() }
        if !prefs.read || listening || state.paused || held != nil { return }
        for e in fresh.dropFirst(quiet.map { $0 + 1 } ?? 0) {
            if let line = D101Core.Speech.of(e, seats: state.seats) { Voice.shared.say(line, prefs) }
        }
    }

    /// 刚掷出、还没滚过的骰子最大能到几；不用滚时为空。
    func spin(_ e: GameEvent) -> Int? {
        guard let opening, e.seq > opening, !rolled.contains(e.id) else { return nil }
        switch e.kind {
        case .roll(let r): return max(6, r.result.total)
        // 花费幸运后会再记一次，不用再滚
        case .check(let c): return (c.luckSpent ?? 0) > 0 ? nil : 100
        case .test: return 20
        default: return nil
        }
    }

    func shown(_ id: String) { rolled.insert(id) }
}

// MARK: - 环境声

struct SoundFile: Codable, Equatable, Identifiable {
    var name: String
    /// 复制到应用目录里的文件名。应用更新后目录会变，所以不存完整路径
    var path: String
    var id: String { path }
}

/// 用户自己导入的环境声，循环播放。只在本机，不发给别人。
@MainActor
final class Ambient: ObservableObject {
    static let shared = Ambient()
    private static let key = "sounds"

    @Published private(set) var files: [SoundFile] = []
    @Published private(set) var playing: String?
    private var player: AVAudioPlayer?
    private var store: Store?
    private var interruptions: AnyCancellable?

    private var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("D101/sounds", isDirectory: true)
    }

    func attach(_ store: Store) {
        self.store = store
        files = store.setting(Self.key, as: [SoundFile].self) ?? []
        // 来电等情况会打断播放，按钮要跟着变
        interruptions = NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).sink { @Sendable note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in
                Ambient.shared.stop()
                Voice.shared.stop()
            }
        }
    }

    private func save(_ next: [SoundFile]) {
        files = next
        store?.setSetting(Self.key, next.isEmpty ? nil : next)
    }

    /// 复制到应用目录，原来的文件移走也不影响。
    func add(_ urls: [URL]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var next = files
        defer { save(next) }
        for url in urls {
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
            let file = SoundFile(name: url.deletingPathExtension().lastPathComponent, path: "\(UUID().uuidString).\(ext)")
            do {
                try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(file.path))
            } catch {
                throw CocError("无法读取“\(file.name)”。如果文件在云盘里，请先下载到本机再添加")
            }
            next.append(file)
        }
    }

    func remove(_ f: SoundFile) {
        if playing == f.path { stop() }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(f.path))
        save(files.filter { $0.path != f.path })
    }

    func play(_ f: SoundFile, volume: Int) throws {
        let url = folder.appendingPathComponent(f.path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocError("找不到“\(f.name)”的文件，可能已经被删除了，请重新添加")
        }
        stop()
        AudioRoute.play()
        let broken = CocError("“\(f.name)”播放不了，请换成 mp3、wav 或 m4a")
        guard let p = try? AVAudioPlayer(contentsOf: url) else { throw broken }
        p.numberOfLoops = -1
        p.volume = Float(min(100, max(0, volume))) / 100
        guard p.play() else { throw broken }
        player = p
        playing = f.path
    }

    func setVolume(_ v: Int) { player?.volume = Float(min(100, max(0, v))) / 100 }

    func stop() {
        player?.stop()
        player = nil
        if playing != nil { playing = nil }
    }
}

/// “桌面”栏里的环境声。
struct AmbientSection: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject private var ambient = Ambient.shared
    @State private var picking = false
    /// 出错原因。这一页在弹出层里，全局提示会被挡住
    @State private var failed = ""

    var body: some View {
        Section {
            ForEach(ambient.files) { f in row(f) }
            Button { picking = true } label: { Label("添加", systemImage: "plus") }
                .accessibilityLabel("添加环境声")
                .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                    attempt {
                        if case .success(let urls) = result { try ambient.add(urls) }
                    }
                }
            if !failed.isEmpty { Text(failed).font(.footnote).foregroundColor(.red) }
        } header: {
            Text("环境声")
        } footer: {
            if ambient.files.isEmpty { Text("可以放自己的雨声、酒馆声，循环播放。只在这台设备上响，不会发给别人。") }
        }
    }

    private func row(_ f: SoundFile) -> some View {
        let on = ambient.playing == f.path
        return HStack(spacing: 10) {
            Text(f.name).fontWeight(on ? .semibold : .regular)
            Spacer(minLength: 0)
            Button(on ? "停下" : "播放") { toggle(f, on) }
                .accessibilityLabel("\(on ? "停下" : "播放")\(f.name)")
            Button { ambient.remove(f) } label: { Image(systemName: "trash") }.accessibilityLabel("移除\(f.name)")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func toggle(_ f: SoundFile, _ on: Bool) {
        if on {
            ambient.stop()
        } else {
            attempt { try ambient.play(f, volume: app.prefs.soundVolume) }
        }
    }

    private func attempt(_ run: () throws -> Void) {
        do {
            try run()
            failed = ""
        } catch { failed = (error as? CocError)?.message ?? error.localizedDescription }
    }
}

// MARK: - 掷骰动效

/// 先滚几下数字再显示结果。结果早已算好，这里只是演示。
struct DiceRoll: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 最大的点数；空表示直接显示结果
    let top: Int?
    let calm: Bool
    let done: () -> Void
    @State private var face = 1
    @State private var finished = false

    private var rolling: Bool { top != nil && !finished && !calm && !reduceMotion }

    func body(content: Content) -> some View {
        content
            .opacity(rolling ? 0 : 1)
            .overlay {
                if rolling {
                    Text("\(face)").font(.title2.monospacedDigit().weight(.bold)).accessibilityHidden(true)
                }
            }
            .task {
                guard let top else { return }
                if rolling {
                    for _ in 0..<10 {
                        face = Int.random(in: 1...max(2, top))
                        try? await Task.sleep(nanoseconds: 65_000_000)
                    }
                }
                finished = true
                done()
            }
    }
}

// MARK: - 设置

/// 设置页的“声音”。
struct SoundSettings: View {
    @EnvironmentObject private var app: AppState

    private func bind<T>(_ key: WritableKeyPath<Prefs, T>) -> Binding<T> {
        Binding(
            get: { app.prefs[keyPath: key] },
            set: { value in
                var p = app.prefs
                p[keyPath: key] = value
                app.services.setPrefs(p)
                Ambient.shared.setVolume(p.soundVolume)
                if !p.read { Voice.shared.stop() }
                app.refresh()
            }
        )
    }

    /// 选过的语音可能已经从系统里删掉
    private func picked(_ all: [AVSpeechSynthesisVoice]) -> Binding<String> {
        let raw = bind(\.readVoice)
        return Binding(
            get: { all.contains { $0.identifier == raw.wrappedValue } ? raw.wrappedValue : "" },
            set: { raw.wrappedValue = $0 }
        )
    }

    var body: some View {
        Section("声音") {
            Toggle(isOn: bind(\.read)) {
                note("朗读主持人和 AI 角色的话", "用系统自带的语音。只读所有人都看得到的内容，私密内容和暗骰不会读出来。文字始终照常显示。")
            }
            voiceRows
            Stepper(value: bind(\.soundVolume), in: 0...100, step: 10) {
                note("环境声音量：\(app.prefs.soundVolume)", "在跑团页的“桌面”栏里添加和播放。")
            }
            Toggle(isOn: bind(\.calm)) {
                note("减弱动效", "掷骰直接显示结果，不再滚动数字。系统里打开了“减弱动态效果”时也一样。")
            }
        }
    }

    @ViewBuilder
    private var voiceRows: some View {
        let voices = Voice.all()
        if voices.isEmpty {
            Text("这台设备上没有中文语音。可以到系统“设置 → 辅助功能 → 朗读内容 → 声音”里下载。").font(.caption).foregroundColor(.secondary)
        } else {
            Picker("语音", selection: picked(voices)) {
                Text("自动").tag("")
                ForEach(voices, id: \.identifier) { v in Text(Voice.label(v)).tag(v.identifier) }
            }
            Stepper("语速：\(app.prefs.readRate)", value: bind(\.readRate), in: -5...5)
            Stepper("朗读音量：\(app.prefs.readVolume)", value: bind(\.readVolume), in: 0...100, step: 10)
            HStack {
                Button("试听", action: sample)
                Button("停下") { Voice.shared.stop() }.accessibilityLabel("停下试听")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Text("不同角色用不同的音高区分。").font(.caption).foregroundColor(.secondary)
        }
    }

    private func note(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(hint).font(.caption).foregroundColor(.secondary)
        }
    }

    private func sample() {
        Voice.shared.stop()
        Voice.shared.say(SpeechLine(role: Seat.kp, text: "雨声盖住了轮子的响动。"), app.prefs)
        Voice.shared.say(SpeechLine(role: "npc:沈医生", text: "这么晚了，你们找谁？"), app.prefs)
    }
}
