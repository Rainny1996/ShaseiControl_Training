import AVFoundation
import Combine
import UIKit

@MainActor final class TrainingVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var enabled = false
    @Published var speakerAllowed = false
    var voiceID = ""
    static var availableVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "zh-CN" }
    }
    @Published private(set) var status = ""
    @Published private(set) var previewing = false
    var onInterruption: (() -> Void)?
    private let audio = AVAudioSession.sharedInstance()
    private let speech = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    private var pendingStart: ((Bool) -> Void)?
    private var sessionActive = false
    private var outputIDs: [String] = []
    private var subscriptions = Set<AnyCancellable>()

    override init() {
        super.init()
        speech.delegate = self
        for name in [AVAudioSession.routeChangeNotification, AVAudioSession.interruptionNotification] {
            NotificationCenter.default.publisher(for: name, object: audio)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    Task { @MainActor in self?.handle(reason: reason, kind: kind) }
                }
                .store(in: &subscriptions)
        }
    }

    func reset() {
        stop()
        enabled = false
        voiceID = ""
        speakerAllowed = false
        status = ""
    }

    func speak(_ text: String, ifIdle: Bool = false) {
        guard enabled, !ifIdle || current == nil else { return }
        play(text, voiceID: voiceID, allowSpeaker: speakerAllowed)
    }

    func speakFocus(_ text: String, onStart: @escaping (Bool) -> Void) {
        guard enabled, current == nil else {
            onStart(false)
            return
        }
        play(text, voiceID: voiceID, allowSpeaker: speakerAllowed)
        if current == nil { onStart(false) }
        else { pendingStart = onStart }
    }

    func preview(voiceID: String) {
        guard UIApplication.shared.applicationState == .active else { return }
        // A settings preview allows the phone speaker for this tap only.
        play("找一个舒适的位置。放松肩膀，保持自然呼吸。", voiceID: voiceID, allowSpeaker: true)
        previewing = current != nil
    }

    func clearPreview() {
        if previewing { stop() }
        if current == nil { status = "" }
    }

    private func play(_ text: String, voiceID: String, allowSpeaker: Bool) {
        guard UIApplication.shared.applicationState == .active else { return }
        stop()
        do {
            try audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try audio.setActive(true)
            sessionActive = true
            let outputs = audio.currentRoute.outputs
            let headset: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
            guard !outputs.isEmpty, outputs.allSatisfy({
                headset.contains($0.portType) || (allowSpeaker && $0.portType == .builtInSpeaker)
            }) else {
                stop()
                status = "当前音频输出未获允许，已保持安静。"
                return
            }
            let voices = Self.availableVoices
            let selected = voices.first { $0.identifier == voiceID }
            guard let voice = selected ?? voices.first(where: { $0.gender == .female }) ?? voices.first else {
                stop()
                status = "未找到本机普通话声音。"
                return
            }
            outputIDs = outputs.map(\.uid).sorted()
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = voice
            current = utterance
            status = !voiceID.isEmpty && selected == nil ? "所选音色不可用，已使用本机其他普通话音色。" : ""
            speech.speak(utterance)
        } catch {
            status = "语音暂不可用，计时可继续。"
            stop()
        }
    }

    func stop() {
        guard current != nil || sessionActive else { return }
        let callback = pendingStart
        pendingStart = nil
        previewing = false
        current = nil
        outputIDs = []
        speech.stopSpeaking(at: .immediate)
        if sessionActive {
            sessionActive = false
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        }
        callback?(false)
    }

    private func handle(reason: UInt?, kind: UInt?) {
        let oldUnavailable = reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        let began = kind == AVAudioSession.InterruptionType.began.rawValue
        let changedOutput = current != nil && audio.currentRoute.outputs.map(\.uid).sorted() != outputIDs
        if oldUnavailable || began || changedOutput {
            stop()
            speakerAllowed = false
            status = "音频已停止，恢复后需要再次操作。"
            onInterruption?()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current = self.current, ObjectIdentifier(current) == id else { return }
            let callback = self.pendingStart
            self.pendingStart = nil
            callback?(true)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        finishPlayback(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didCancel utterance: AVSpeechUtterance) {
        finishPlayback(utterance)
    }

    private nonisolated func finishPlayback(_ utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current = self.current, ObjectIdentifier(current) == id else { return }
            self.stop()
        }
    }
}
