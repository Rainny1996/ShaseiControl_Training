import AVFoundation
import Combine

@MainActor final class AudioProbe: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var route = ""
    @Published private(set) var personalOutput = false
    @Published private(set) var speaking = false
    @Published var result = "等待试听"
    var interruption: (() -> Void)?
    private let session = AVAudioSession.sharedInstance()
    private let synth = AVSpeechSynthesizer()
    private var utterance: AVSpeechUtterance?
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        synth.delegate = self
        refreshRoute()
        for name in [AVAudioSession.routeChangeNotification, AVAudioSession.interruptionNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name,
                object: session, queue: .main) { [weak self] note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                Task { @MainActor in
                    guard let self else { return }
                    self.refreshRoute()
                    if (self.speaking && reason != nil && !self.personalOutput) ||
                        reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue ||
                        type == AVAudioSession.InterruptionType.began.rawValue {
                        self.stop()
                        self.result = "收到音频中断。请观察扬声器与计时。"
                        self.interruption?()
                    }
                }
            }
            observers.append(observer)
        }
    }

    private func refreshRoute() {
        let outputs = session.currentRoute.outputs
        route = outputs.map { $0.portType.rawValue }.joined(separator: ", ")
        let privatePorts: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
        personalOutput = !outputs.isEmpty && outputs.allSatisfy { privatePorts.contains($0.portType) }
    }

    func play(allowSpeaker: Bool, allowHeadset: Bool, queueProbe: Bool = false) {
        stop()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
            refreshRoute()
            // Bluetooth port type cannot establish that the connected output is a personal headset.
            guard (personalOutput && allowHeadset) || (allowSpeaker && session.currentRoute.outputs.allSatisfy({
                $0.portType == .builtInSpeaker
            }) && !session.currentRoute.outputs.isEmpty) else {
                stop()
                result = "当前输出未获允许。"
                return
            }
            let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "zh-CN" }
            guard let voice = voices.first(where: { $0.gender == .female }) ?? voices.first else {
                stop()
                result = "没有可用的普通话声音。"
                return
            }
            let phrase = AVSpeechUtterance(string: String(repeating: "这是间序的离线音频测试。请观察声音输出。", count: 8))
            phrase.voice = voice
            utterance = phrase
            speaking = true
            result = "播放中 · " + voice.name
            synth.speak(phrase)
            if queueProbe {
                let pending = AVSpeechUtterance(string: "待播标记：第二句。")
                pending.voice = voice
                utterance = pending
                result = "正在播放第一句，第二句已排队。"
                synth.speak(pending)
            }
        } catch {
            stop()
            result = "音频会话启动失败。"
        }
    }

    func stop() {
        utterance = nil
        synth.stopSpeaking(at: .immediate)
        speaking = false
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        let identifier = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current = self.utterance,
                ObjectIdentifier(current) == identifier else { return }
            self.stop()
            self.result = "试听完成"
        }
    }
}
