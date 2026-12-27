import AVFoundation
import D101Core
@preconcurrency import Speech
import SwiftUI

/// 把说的话转成文字，先放进输入框，不自动发送。
@MainActor
final class Dictation: ObservableObject {
    enum Denied: Error { case microphone, speech }

    /// 正在听
    @Published private(set) var listening = false
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// 每次口述一个编号，迟到的结果不会改到之后写的内容
    private var turn = 0
    private var onText: ((String) -> Void)?

    /// - Parameter onText: 到目前为止听到的全部文字
    func start(_ onText: @escaping (String) -> Void) async throws {
        cancel()
        let mine = turn
        guard await Self.askSpeech() else { throw Denied.speech }
        guard mine == turn else { return }
        guard await Self.askMicrophone() else { throw Denied.microphone }
        // 等权限的时候可能已经离开或发送了
        if mine != turn { return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), recognizer.isAvailable else {
            throw CocError("现在不能识别语音，可能没有联网。可以稍后再试，或用键盘上的听写键")
        }
        do {
            try AudioRoute.record()
        } catch {
            throw CocError("麦克风打不开，可能正被别的 App 使用")
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            AudioRoute.play()
            throw CocError("没有找到可用的麦克风")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        Self.tap(input, request)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            AudioRoute.play()
            throw CocError("麦克风打不开，可能正被别的 App 使用")
        }
        self.engine = engine
        self.request = request
        self.onText = onText
        listening = true
        task = Self.recognize(recognizer, request) { [weak self] text, done in
            Task { @MainActor [weak self] in self?.heard(mine, text, done) }
        }
    }

    private func heard(_ mine: Int, _ text: String?, _ done: Bool) {
        guard mine == turn else { return }
        if let text, !text.isEmpty { onText?(text) }
        if done { cancel() }
    }

    /// 说完了：不再听，等最后一次结果。
    func finish() {
        guard listening else { return }
        silence()
        request?.endAudio()
    }

    /// 立刻结束，之后的结果也不要了。
    func cancel() {
        turn += 1
        silence()
        task?.cancel()
        task = nil
        request = nil
        onText = nil
    }

    private func silence() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        listening = false
        AudioRoute.play()
    }

    // 下面几处的回调不在主线程上，不能带主线程隔离

    nonisolated private static func tap(_ input: AVAudioInputNode, _ request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func recognize(
        _ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest, _ heard: @escaping @Sendable (String?, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            heard(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }

    nonisolated private static func askSpeech() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in done.resume(returning: status == .authorized) }
        }
    }

    nonisolated private static func askMicrophone() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { ok in done.resume(returning: ok) }
        }
    }
}

/// 说话输入的说明和权限提示，单独放一处，免得主界面太长。
struct VoiceAlerts: ViewModifier {
    @Environment(\.openURL) private var openURL
    @Binding var ask: Bool
    @Binding var help: String?
    let start: () -> Void

    func body(content: Content) -> some View {
        content
            .alert("说话输入", isPresented: $ask) {
                Button("知道了，开始说话") { start() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("声音由 Apple 的语音识别处理，可能会联网发送到 Apple 的服务器；D101 只收到转好的文字，不保存录音。文字先放进输入框，改好再发。")
            }
            .alert("用不了说话输入", isPresented: Binding(get: { help != nil }, set: { if !$0 { help = nil } })) {
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(help ?? "")
            }
    }
}
