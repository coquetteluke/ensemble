import SwiftUI
import AppKit
import AVFoundation
import Speech
import Security
import EnsembleKit

/// Why dictation cannot run, and where to fix it.
struct DictationProblem: Equatable {
    let message: String
    /// A System Settings pane that fixes it, when there is one.
    var settingsURL: URL?

    static let microphoneDenied = DictationProblem(
        message: "Microphone access is off for Ensemble. Turn it on in System Settings > Privacy & Security > Microphone.",
        settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"))
    static let speechDenied = DictationProblem(
        message: "Speech recognition is off for Ensemble. Turn it on in System Settings > Privacy & Security > Speech Recognition.",
        settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"))
    static let restricted = DictationProblem(message: "Dictation is restricted on this Mac.")
    static let notInThisBuild = DictationProblem(message: "This build of Ensemble does not ask for microphone access, so it cannot dictate.")
}

/// Voice dictation for the composer, with Apple's Speech framework (on-device when the Mac supports it for the
/// language). Text streams into the composer at the cursor; press the button again or Esc to stop.
@Observable @MainActor
final class DictationController {
    enum Phase: Equatable {
        case idle
        case starting
        case recording
        case unavailable(DictationProblem)
    }

    private(set) var phase: Phase = .idle
    /// Microphone level, 0 to 1, for the button.
    private(set) var level: Double = 0
    /// The speech model is downloading (the first time only, a few hundred MB from Apple).
    private(set) var downloadingModel = false
    /// Recording stopped and the model is turning it into text (Whisper and OpenAI).
    private(set) var transcribing = false

    /// The composer marks where dictated text goes (the cursor or selection) when recording starts.
    @ObservationIgnored var onBegin: (() -> Void)?
    /// The whole transcription so far; the composer replaces what it inserted last time.
    @ObservationIgnored var onText: ((String) -> Void)?
    /// No more text will come.
    @ObservationIgnored var onEnd: (() -> Void)?

    @ObservationIgnored private var engine: (any DictationBackend)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var escapeMonitor: Any?
    @ObservationIgnored private var finishTimeout: Task<Void, Never>?
    /// What runs once dictation has put in its last words (Send pressed while dictating).
    @ObservationIgnored private var afterFinish: (() -> Void)?

    /// For snapshots: draws the button as recording.
    init(previewPhase: Phase = .idle, previewLevel: Double = 0) {
        phase = previewPhase
        level = previewLevel
    }

    var isRecording: Bool { phase == .recording || phase == .starting }

    /// Listening, or still turning what was said into text.
    var isBusy: Bool { isRecording || transcribing }

    /// Stops listening and runs `action` once the last words are in the message box (at once when not dictating).
    /// Send uses it, so a message never leaves without the end of what was said.
    func finish(then action: @escaping () -> Void) {
        guard isBusy else {
            action()
            return
        }
        afterFinish = action
        if isRecording { stop() }
    }

    var problem: DictationProblem? {
        if case .unavailable(let problem) = phase { return problem }
        return nil
    }

    func toggle() {
        // A press while the recording is being turned into text waits for that text.
        guard !transcribing else { return }
        if isRecording { stop() } else { Task { await start() } }
    }

    func dismissProblem() {
        if problem != nil { phase = .idle }
    }

    func start() async {
        guard !isRecording else { return }
        tearDown(notify: true)
        if let problem = Self.buildProblem() {
            phase = .unavailable(problem)
            return
        }
        phase = .starting
        generation += 1
        let current = generation
        if let problem = await DictationPermissions.check() {
            if generation == current { phase = .unavailable(problem) }
            return
        }
        guard generation == current, phase == .starting else { return }
        onBegin?()
        do {
            let engine = try await DictationEngines.make(locale: Locale.current, onDownload: { [weak self] downloading in
                Task { @MainActor in if self?.generation == current { self?.downloadingModel = downloading } }
            })
            downloadingModel = false
            // Stopped while the model was loading.
            guard generation == current, phase == .starting else {
                engine.cancel()
                return
            }
            self.engine = engine
            try await engine.start(
                onText: { [weak self] text, isFinal in
                    Task { @MainActor in self?.received(text, isFinal: isFinal, generation: current) }
                },
                onLevel: { [weak self] level in
                    Task { @MainActor in if self?.generation == current { self?.level = level } }
                },
                onEnd: { [weak self] message in
                    Task { @MainActor in self?.ended(message, generation: current) }
                })
            phase = .recording
            installEscapeMonitor()
        } catch let error as DictationFailure {
            downloadingModel = false
            guard generation == current else { return }
            tearDown(notify: true)
            phase = .unavailable(DictationProblem(message: error.message))
        } catch {
            downloadingModel = false
            guard generation == current else { return }
            tearDown(notify: true)
            phase = .unavailable(DictationProblem(message: "Dictation could not start: \(error.localizedDescription)"))
        }
    }

    /// Stops listening; the last words still being recognised are added before dictation ends.
    func stop() {
        guard isRecording else { return }
        phase = .idle
        level = 0
        removeEscapeMonitor()
        guard let engine else {
            tearDown(notify: true)
            return
        }
        engine.finish()
        let current = generation
        let waits = engine.waitsForText
        transcribing = waits
        finishTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(waits ? 120 : 3))
            if self?.generation == current { self?.tearDown(notify: true) }
        }
    }

    /// Stops at once and drops anything not yet recognised (the message is being sent).
    func cancel() {
        afterFinish = nil
        let wasActive = isRecording || engine != nil
        if isRecording { phase = .idle }
        level = 0
        if wasActive { tearDown(notify: true) }
    }

    private func received(_ text: String, isFinal: Bool, generation current: Int) {
        guard generation == current, engine != nil else { return }
        onText?(text)
        // A result that ended dictation by itself (the recogniser's time limit): the button stops showing recording.
        if isFinal {
            tearDown(notify: true)
            if phase == .recording { phase = .idle }
        }
    }

    private func ended(_ message: String?, generation current: Int) {
        guard generation == current else { return }
        let wasRecording = phase == .recording
        let wasTranscribing = transcribing
        tearDown(notify: true)
        if wasRecording { phase = .idle }
        if let message, wasRecording || wasTranscribing { phase = .unavailable(DictationProblem(message: message)) }
    }

    private func tearDown(notify: Bool) {
        downloadingModel = false
        transcribing = false
        finishTimeout?.cancel()
        finishTimeout = nil
        removeEscapeMonitor()
        let hadEngine = engine != nil
        engine?.cancel()
        engine = nil
        generation += 1
        level = 0
        if notify, hadEngine { onEnd?() }
        if let action = afterFinish {
            afterFinish = nil
            // After the message box has taken the last text.
            DispatchQueue.main.async(execute: action)
        }
    }

    /// Esc stops dictation before anything else sees it (otherwise it would stop the agent).
    private func installEscapeMonitor() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard event.keyCode == 53, modifiers.isEmpty else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isRecording else { return false }
                self.stop()
                return true
            }
            return handled ? nil : event
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    /// Microphone access needs the usage descriptions in Info.plist, and the audio input entitlement under the
    /// hardened runtime. Without them macOS would end the app or record silence, so the button explains instead.
    static func buildProblem() -> DictationProblem? {
        let info = Bundle.main.infoDictionary ?? [:]
        guard info["NSMicrophoneUsageDescription"] != nil, info["NSSpeechRecognitionUsageDescription"] != nil else {
            return .notInThisBuild
        }
        if CodeSignature.hasHardenedRuntime, !CodeSignature.hasEntitlement("com.apple.security.device.audio-input") {
            return .notInThisBuild
        }
        return nil
    }
}

/// Asks for microphone access the first time, and reports a refusal. Speech recognition access is asked for only when
/// the older recogniser is used (`speechCheck`): Apple's on-device speech model does not need it.
enum DictationPermissions {
    static func check() async -> DictationProblem? {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return nil
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission() ? nil : .microphoneDenied
        default:
            // A refusal saved for an older build can hide behind a fresh install: AVCaptureDevice may still ask.
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return nil
            case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio) ? nil : .microphoneDenied
            case .restricted: return .restricted
            default: return .microphoneDenied
            }
        }
    }

    /// Speech recognition access, for `SFSpeechRecognizer`.
    static func speechCheck() async -> DictationProblem? {
        switch await speechStatus() {
        case .authorized: return nil
        case .restricted: return .restricted
        default: return .speechDenied
        }
    }

    private nonisolated static func speechStatus() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in continuation.resume(returning: status) }
        }
    }
}

struct DictationFailure: Error {
    let message: String
}

/// One way of turning the microphone into text. `onText` gets the whole transcription so far each time; `isFinal`
/// true means the recogniser ended by itself. `onEnd` comes once, with a message when something went wrong.
protocol DictationBackend: AnyObject, Sendable {
    func start(onText: @escaping @Sendable (String, Bool) -> Void, onLevel: @escaping @Sendable (Double) -> Void,
               onEnd: @escaping @Sendable (String?) -> Void) async throws
    /// Stops the microphone; what was heard is still turned into text.
    func finish()
    /// Stops at once.
    func cancel()
    /// True when the text only comes after `finish` (the whole recording is transcribed then).
    var waitsForText: Bool { get }
}

extension DictationBackend {
    var waitsForText: Bool { false }
}

/// Picks the best recogniser this Mac has: Apple's on-device speech model (`SpeechTranscriber`, the one Notes and
/// Voice Memos use, downloaded once), else the dictation model, else the older `SFSpeechRecognizer`.
enum DictationEngines {
    static func make(locale: Locale, onDownload: @escaping @Sendable (Bool) -> Void) async throws -> any DictationBackend {
        switch DictationModelChoice.current {
        case .whisper:
            if let problem = WhisperLocal.problem() { throw DictationFailure(message: problem) }
            return RecordingDictationEngine(previewsInterim: true, transcribe: { try await WhisperLocal.transcribe($0) })
        case .apple:
            break
        case let cloud:
            if let problem = CloudTranscriber.problem(for: cloud) { throw DictationFailure(message: problem) }
            return RecordingDictationEngine(transcribe: { try await CloudTranscriber.transcribe($0, with: cloud) })
        }
        if let engine = try await AnalyzerDictationEngine.make(locale: locale, onDownload: onDownload) { return engine }
        if let problem = await DictationPermissions.speechCheck() { throw DictationFailure(message: problem.message) }
        return try DictationEngine(locale: locale)
    }

    /// Downloads the speech model ahead of the first dictation (the setup screen). False when this Mac has none for
    /// the language, in which case the older recogniser is used and nothing needs downloading.
    static func prepareModel(locale: Locale = .current) async throws -> Bool {
        guard let module = await AnalyzerDictationEngine.bestModule(for: locale) else { return false }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        return true
    }

    /// True when the speech model for `locale` is on this Mac already.
    static func modelInstalled(locale: Locale = .current) async -> Bool {
        guard let module = await AnalyzerDictationEngine.bestModule(for: locale) else { return false }
        return await AssetInventory.status(forModules: [module]) == .installed
    }
}

/// Dictation with `SpeechAnalyzer` (macOS 26): the microphone's audio is converted to the model's format and streamed
/// in; volatile results replace each other until a final one fixes that stretch of speech.
final class AnalyzerDictationEngine: DictationBackend, @unchecked Sendable {
    private enum Model {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let transcriber): transcriber
            case .dictation(let transcriber): transcriber
            }
        }
    }

    private let model: Model
    private let format: AVAudioFormat
    private let analyzer: SpeechAnalyzer
    private let audio = AVAudioEngine()
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var lastLevelTime: TimeInterval = 0
    private var ended = false

    private init(model: Model, format: AVAudioFormat) {
        self.model = model
        self.format = format
        analyzer = SpeechAnalyzer(modules: [model.module])
    }

    /// The best speech module for `locale`, or nil when this Mac has none.
    static func bestModule(for locale: Locale) async -> (any SpeechModule)? {
        await bestModel(for: locale)?.module
    }

    private static func bestModel(for locale: Locale) async -> Model? {
        if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            return .speech(SpeechTranscriber(locale: supported, preset: .progressiveTranscription))
        }
        if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            return .dictation(DictationTranscriber(locale: supported, preset: .progressiveLongDictation))
        }
        return nil
    }

    /// Nil when this Mac has no on-device model for the language. Downloads the model the first time.
    static func make(locale: Locale, onDownload: @escaping @Sendable (Bool) -> Void) async throws -> AnalyzerDictationEngine? {
        guard let model = await bestModel(for: locale) else { return nil }
        let module = model.module
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            onDownload(true)
            defer { onDownload(false) }
            do {
                try await request.downloadAndInstall()
            } catch {
                throw DictationFailure(message: "The speech model could not download: \(error.localizedDescription)")
            }
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { return nil }
        return AnalyzerDictationEngine(model: model, format: format)
    }

    func start(onText: @escaping @Sendable (String, Bool) -> Void, onLevel: @escaping @Sendable (Double) -> Void,
               onEnd: @escaping @Sendable (String?) -> Void) async throws {
        let input = audio.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw DictationFailure(message: "No microphone is available.")
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw DictationFailure(message: "The microphone's audio could not be converted for the speech model.")
        }
        // Better quality on a downsample than the default.
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        lock.withLock {
            self.converter = converter
            self.continuation = continuation
        }

        resultsTask = Task { [model, weak self] in
            var finished = ""
            var volatile = ""
            func joined() -> String { Self.join(finished, volatile) }
            do {
                switch model {
                case .speech(let transcriber):
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        if result.isFinal { finished = Self.join(finished, text); volatile = "" } else { volatile = text }
                        onText(joined(), false)
                    }
                case .dictation(let transcriber):
                    for try await result in transcriber.results {
                        let text = String(result.text.characters)
                        if result.isFinal { finished = Self.join(finished, text); volatile = "" } else { volatile = text }
                        onText(joined(), false)
                    }
                }
                self?.endOnce { onEnd(nil) }
            } catch is CancellationError {
                self?.endOnce { onEnd(nil) }
            } catch {
                self?.endOnce { onEnd("Dictation stopped: \(error.localizedDescription)") }
            }
        }

        do {
            try await analyzer.prepareToAnalyze(in: format)
            try await analyzer.start(inputSequence: stream)
        } catch {
            resultsTask?.cancel()
            throw DictationFailure(message: "The speech model could not start: \(error.localizedDescription)")
        }

        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            self?.receive(buffer, onLevel: onLevel)
        }
        audio.prepare()
        do {
            try audio.start()
        } catch {
            input.removeTap(onBus: 0)
            cancel()
            throw DictationFailure(message: "The microphone could not start: \(error.localizedDescription)")
        }
    }

    func finish() {
        stopAudio()
        lock.withLock { continuation }?.finish()
        let analyzer = self.analyzer
        Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
    }

    func cancel() {
        stopAudio()
        lock.withLock { continuation }?.finish()
        let analyzer = self.analyzer
        Task { await analyzer.cancelAndFinishNow() }
        resultsTask?.cancel()
    }

    private func endOnce(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in
            guard !ended else { return false }
            ended = true
            return true
        }
        if first { body() }
    }

    private func stopAudio() {
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
    }

    /// Converts one microphone buffer to the model's format and passes it on.
    private func receive(_ buffer: AVAudioPCMBuffer, onLevel: @Sendable (Double) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        let (converter, continuation, due) = lock.withLock { () -> (AVAudioConverter?, AsyncStream<AnalyzerInput>.Continuation?, Bool) in
            let due = now - lastLevelTime > 0.06
            if due { lastLevelTime = now }
            return (self.converter, self.continuation, due)
        }
        if due { onLevel(DictationEngine.level(of: buffer)) }
        guard let converter, let continuation else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return }
        continuation.yield(AnalyzerInput(buffer: output))
    }

    /// Joins two stretches of transcription with one space between them.
    private static func join(_ first: String, _ second: String) -> String {
        if first.isEmpty { return second.trimmingCharacters(in: .whitespaces) }
        if second.isEmpty { return first }
        let needsSpace = !(first.last?.isWhitespace ?? true) && !(second.first?.isWhitespace ?? true)
        return first + (needsSpace ? " " : "") + second
    }
}

/// The audio and recognition work with the older `SFSpeechRecognizer`, for Macs without the on-device speech model.
/// Not on the main actor: the microphone tap and the recogniser call back on their own threads, and only plain values
/// cross back.
final class DictationEngine: DictationBackend, @unchecked Sendable {
    typealias Failure = DictationFailure

    private let recognizer: SFSpeechRecognizer
    private let audio = AVAudioEngine()
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var lastLevelTime: TimeInterval = 0

    init(locale: Locale) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer() else {
            throw Failure(message: "Speech recognition does not support \(locale.identifier).")
        }
        guard recognizer.isAvailable else {
            throw Failure(message: "Speech recognition is not available right now.")
        }
        self.recognizer = recognizer
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
    }

    var onDevice: Bool { request.requiresOnDeviceRecognition }

    func start(onText: @escaping @Sendable (String, Bool) -> Void, onLevel: @escaping @Sendable (Double) -> Void,
               onEnd: @escaping @Sendable (String?) -> Void) async throws {
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw Failure(message: "No microphone is available.")
        }
        let request = self.request
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            self?.report(level: Self.level(of: buffer), to: onLevel)
        }
        audio.prepare()
        do {
            try audio.start()
        } catch {
            input.removeTap(onBus: 0)
            throw Failure(message: "The microphone could not start: \(error.localizedDescription)")
        }
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result {
                onText(result.bestTranscription.formattedString, result.isFinal)
                if result.isFinal { onEnd(nil) }
            } else if let error {
                let nsError = error as NSError
                // 216 and 301: the task was cancelled; 1110: no speech heard. Neither is worth a message.
                let quiet = [216, 301, 1110].contains(nsError.code)
                onEnd(quiet ? nil : "Dictation stopped: \(error.localizedDescription)")
            }
        }
        lock.withLock { self.task = task }
    }

    /// Stops the microphone; the recogniser finishes what it heard.
    func finish() {
        stopAudio()
        request.endAudio()
    }

    func cancel() {
        stopAudio()
        request.endAudio()
        lock.withLock { task }?.cancel()
    }

    private func stopAudio() {
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
    }

    private func report(level: Double, to onLevel: @Sendable (Double) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        let due = lock.withLock { () -> Bool in
            guard now - lastLevelTime > 0.06 else { return false }
            lastLevelTime = now
            return true
        }
        if due { onLevel(level) }
    }

    /// Loudness of a buffer mapped to 0...1 (-50 dB and below is 0).
    static func level(of buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += data[index] * data[index] }
        let rms = (sum / Float(count)).squareRoot()
        let decibels = 20 * log10(max(rms, 0.000_01))
        return Double(min(max((decibels + 50) / 50, 0), 1))
    }
}

/// Facts about the running app's code signature.
enum CodeSignature {
    static var hasHardenedRuntime: Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let flags = dictionary[kSecCodeInfoFlags as String] as? UInt32 else { return false }
        return flags & SecCodeSignatureFlags.runtime.rawValue != 0
    }

    static func hasEntitlement(_ name: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, name as CFString, nil)
        return (value as? Bool) == true
    }
}

/// The composer's microphone button: plain when idle, filled with a level ring while recording.
struct DictationButton: View {
    let dictation: DictationController
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let recording = dictation.isRecording
        Button {
            dictation.toggle()
        } label: {
            ZStack {
                Circle()
                    .fill(recording ? theme.danger.opacity(0.16) : (hovering ? theme.hover : .clear))
                if recording {
                    Circle()
                        .strokeBorder(theme.danger.opacity(0.35 + 0.65 * dictation.level), lineWidth: theme.z(1.5))
                        .scaleEffect(1 + 0.12 * dictation.level)
                }
                if dictation.downloadingModel || dictation.transcribing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: recording ? "mic.fill" : "mic")
                        .font(theme.font(size: 13.5))
                        .foregroundStyle(recording ? theme.danger : theme.textSecondary)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: theme.z(30), height: theme.z(30))
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.08), value: dictation.level)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(dictation.transcribing ? "Turning your speech into text"
              : dictation.downloadingModel ? "Downloading the speech model (first use only)"
              : (recording ? "Stop dictation (Esc)" : "Dictate"))
        .accessibilityLabel(recording ? "Stop dictation" : "Dictate")
    }
}

/// Above the text when dictation cannot run: what is wrong and, when it helps, a button to the right Settings pane.
struct DictationProblemRow: View {
    let problem: DictationProblem
    let onDismiss: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.z(8)) {
            Image(systemName: "mic.slash")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.warning)
            Text(problem.message)
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: theme.z(4))
            if let url = problem.settingsURL {
                Button("Open Settings") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.plain)
                    .font(theme.font(size: 12, weight: .medium))
                    .foregroundStyle(theme.accent)
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(theme.font(size: 9, weight: .bold))
                    .foregroundStyle(theme.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Hide this message")
            .accessibilityLabel("Hide this message")
        }
        .padding(.horizontal, theme.z(10))
        .padding(.vertical, theme.z(7))
        .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(theme.raisedFill))
    }
}
