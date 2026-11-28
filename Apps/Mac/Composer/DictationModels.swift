import Foundation
import AVFoundation
import EnsembleKit

/// Which model turns dictation into text (Settings > General > Dictation, and the setup screen).
enum DictationModelChoice: String, CaseIterable, Identifiable {
    /// Apple's on-device speech model: text appears while you speak.
    case apple
    /// Whisper large-v3-turbo through whisper.cpp on this Mac: text appears when you stop.
    case whisper
    // Cloud services, each with the user's own API key: text appears when you stop.
    case openai
    case gemini
    case openrouter
    case groq
    case deepgram
    case elevenlabs

    static let storageKey = "dictationModel"

    var id: String { rawValue }

    static var current: DictationModelChoice {
        UserDefaults.standard.string(forKey: storageKey).flatMap(DictationModelChoice.init(rawValue:)) ?? .apple
    }

    static var cloud: [DictationModelChoice] { allCases.filter(\.isCloud) }

    var isCloud: Bool { self != .apple && self != .whisper }

    var title: String {
        switch self {
        case .apple: "Apple, on this Mac"
        case .whisper: "Whisper, on this Mac"
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .openrouter: "OpenRouter"
        case .groq: "Groq"
        case .deepgram: "Deepgram"
        case .elevenlabs: "ElevenLabs"
        }
    }

    /// The service's name, for "Uses your ... key".
    var service: String {
        switch self {
        case .gemini: "Google AI Studio"
        default: title
        }
    }

    var detail: String {
        switch self {
        case .apple: "Text appears as you speak. Free and private."
        case .whisper: "More accurate with code words and names. Text appears when you stop. Free and private."
        case .openai: "GPT-Transcribe, OpenAI's newest. Very accurate. About 1 cent per 2 minutes."
        case .gemini: "Gemini 3.5 Transcribe, Google's speech model. Among the most accurate."
        case .openrouter: "Any model on OpenRouter that hears audio: OpenAI's GPT Audio, Google's Gemini and more, on your OpenRouter credits."
        case .groq: "Whisper large-v3-turbo in Groq's cloud. The fastest, and very cheap."
        case .deepgram: "Nova-3. Fast and accurate, with free credit to start."
        case .elevenlabs: "Scribe v3. The most accurate in independent tests, with a free monthly allowance."
        }
    }

    var symbol: String {
        switch self {
        case .apple: "apple.logo"
        case .whisper: "waveform"
        default: "cloud"
        }
    }

    /// Where the user gets a key for this service.
    var keyPage: URL? {
        switch self {
        case .openai: URL(string: "https://platform.openai.com/api-keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .openrouter: URL(string: "https://openrouter.ai/keys")
        case .groq: URL(string: "https://console.groq.com/keys")
        case .deepgram: URL(string: "https://console.deepgram.com")
        case .elevenlabs: URL(string: "https://elevenlabs.io/app/settings/api-keys")
        case .apple, .whisper: nil
        }
    }

    var keyPlaceholder: String {
        switch self {
        case .openai: "sk-..."
        case .openrouter: "sk-or-..."
        case .gemini: "AIza..."
        case .groq: "gsk_..."
        default: "API key"
        }
    }
}

/// Words the transcriber is told to expect, so code terms come out spelled the way a programmer writes them.
enum DictationVocabulary {
    static let terms = ["Swift", "SwiftUI", "Xcode", "GitHub", "README", "JSON", "API", "CLI", "npm", "macOS", "iOS",
                        "Ensemble", "OpenCode", "Claude", "Gemini", "pull request", "commit", "push"]
    static let prompt = "A developer talking to an AI coding agent about their code: Swift, SwiftUI, Xcode, GitHub, "
        + "commit, push, pull request, README, JSON, API, CLI, npm, macOS, iOS, Ensemble, OpenCode, Claude, Gemini."
}

/// Dictation with a model that takes finished recordings (Whisper and the cloud services), made to feel live: the
/// microphone's audio is converted to 16 kHz mono as it arrives, and each time you pause the stretch since the last
/// pause is sent off, so its text lands in the message box while you keep talking. With `previewsInterim` (Whisper on
/// this Mac, where a run costs nothing) the stretch you are still speaking is transcribed every moment too and shown
/// until its final text replaces it. Stretches are transcribed one at a time, in order. On stop, the last stretch is
/// sent and dictation ends when every stretch has its text.
final class RecordingDictationEngine: DictationBackend, @unchecked Sendable {
    typealias Transcribe = @Sendable (URL) async throws -> String

    private let transcribe: Transcribe
    private let previewsInterim: Bool
    private let audio = AVAudioEngine()
    private let lock = NSLock()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var lastLevelTime: TimeInterval = 0
    private var ended = false
    private var onText: (@Sendable (String, Bool) -> Void)?
    private var onEnd: (@Sendable (String?) -> Void)?

    // The recording and where the stretch being spoken starts (sample indices at 16 kHz).
    private var samples: [Float] = []
    private var stretchStart = 0
    private var heardSpeech = false
    private var silentSamples = 0

    // Text so far: each finished stretch's, in order, and the preview of the stretch being spoken.
    private var finals: [String] = []
    private var interim = ""
    private var failure: String?
    /// The stretches waiting for text, run one after another.
    private var queue: Task<Void, Never>?
    private var queued = 0
    private var previewTask: Task<Void, Never>?
    private var previewTimer: Task<Void, Never>?

    private static let rate = 16_000
    /// Quieter than this (RMS) is silence.
    private static let silenceLevel: Float = 0.012
    /// A pause this long ends a stretch.
    private static let pauseSamples = Int(0.65 * Double(rate))
    /// A stretch shorter than this waits for the next pause (single words come out badly on their own).
    private static let shortestStretch = Int(1.2 * Double(rate))
    /// A stretch is cut here even without a pause.
    private static let longestStretch = 25 * rate

    var waitsForText: Bool { true }

    init(previewsInterim: Bool = false, transcribe: @escaping Transcribe) {
        self.previewsInterim = previewsInterim
        self.transcribe = transcribe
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
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        lock.withLock {
            self.converter = converter
            self.onText = onText
            self.onEnd = onEnd
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            self?.receive(buffer, onLevel: onLevel)
        }
        audio.prepare()
        do {
            try audio.start()
        } catch {
            input.removeTap(onBus: 0)
            throw DictationFailure(message: "The microphone could not start: \(error.localizedDescription)")
        }
        if previewsInterim {
            previewTimer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(1200))
                    self?.preview()
                }
            }
        }
    }

    func finish() {
        stopAudio()
        previewTimer?.cancel()
        lock.withLock { previewTask }?.cancel()
        // The stretch still being spoken goes too, if it has speech in it.
        let last = lock.withLock { () -> [Float]? in
            interim = ""
            defer { stretchStart = samples.count; heardSpeech = false }
            guard heardSpeech, samples.count - stretchStart > Self.rate / 3 else { return nil }
            return Array(samples[stretchStart...])
        }
        if let last { enqueue(last) }
        let waiting = lock.withLock { queue }
        Task { [weak self] in
            await waiting?.value
            guard let self else { return }
            // The last stretch may have been queued after `waiting` was read.
            while let more = self.lock.withLock({ self.queued > 0 ? self.queue : nil }) { await more.value }
            let (texts, failure) = self.lock.withLock { (self.finals, self.failure) }
            self.endOnce(texts.isEmpty ? failure : nil)
        }
    }

    func cancel() {
        stopAudio()
        previewTimer?.cancel()
        lock.withLock { previewTask }?.cancel()
        lock.withLock { queue }?.cancel()
        endOnce(nil)
    }

    private func endOnce(_ message: String?) {
        let callback = lock.withLock { () -> (@Sendable (String?) -> Void)? in
            guard !ended else { return nil }
            ended = true
            return onEnd
        }
        callback?(message)
    }

    private func stopAudio() {
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
    }

    /// Everything said so far, as the message box shows it.
    private func emit() {
        let (text, deliver) = lock.withLock { () -> (String, (@Sendable (String, Bool) -> Void)?) in
            let parts = finals + (interim.isEmpty ? [] : [interim])
            return (parts.joined(separator: " "), ended ? nil : onText)
        }
        deliver?(text, false)
    }

    /// Sends a stretch off after the ones already waiting.
    private func enqueue(_ stretch: [Float]) {
        let transcribe = self.transcribe
        lock.withLock {
            let previous = queue
            queued += 1
            queue = Task { [weak self] in
                await previous?.value
                defer { if let self { self.lock.withLock { self.queued -= 1 } } }
                guard !Task.isCancelled, let self else { return }
                do {
                    let text = try await Self.run(stretch, transcribe)
                    self.lock.withLock {
                        if !text.isEmpty { self.finals.append(text) }
                        self.interim = ""
                    }
                    self.emit()
                } catch is CancellationError {
                } catch let failure as DictationFailure {
                    self.lock.withLock { self.failure = failure.message }
                } catch {
                    self.lock.withLock { self.failure = "Dictation could not be turned into text: \(error.localizedDescription)" }
                }
            }
        }
    }

    /// The stretch being spoken, transcribed for the preview (when no final is being worked on).
    private func preview() {
        let stretch = lock.withLock { () -> [Float]? in
            guard previewTask == nil, !ended, queued == 0, heardSpeech,
                  samples.count - stretchStart > Int(0.8 * Double(Self.rate)) else { return nil }
            return Array(samples[stretchStart...])
        }
        guard let stretch else { return }
        let transcribe = self.transcribe
        let task = Task { [weak self] in
            let text = try? await Self.run(stretch, transcribe)
            guard let self else { return }
            self.lock.withLock { self.previewTask = nil }
            guard !Task.isCancelled, let text else { return }
            let stillOpen = self.lock.withLock { () -> Bool in
                guard self.queued == 0, self.heardSpeech else { return false }
                self.interim = text
                return true
            }
            if stillOpen { self.emit() }
        }
        lock.withLock { previewTask = task }
    }

    private static func run(_ stretch: [Float], _ transcribe: Transcribe) async throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-dictation-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeWAV(stretch, sampleRate: rate, to: file)
        return try await transcribe(file).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func receive(_ buffer: AVAudioPCMBuffer, onLevel: @Sendable (Double) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        let (converter, due) = lock.withLock { () -> (AVAudioConverter?, Bool) in
            let due = now - lastLevelTime > 0.06
            if due { lastLevelTime = now }
            return (self.converter, due)
        }
        if due { onLevel(DictationEngine.level(of: buffer)) }
        guard let converter else { return }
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
        guard status != .error, output.frameLength > 0, let data = output.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
        var sum: Float = 0
        for value in chunk { sum += value * value }
        let loud = (sum / Float(max(chunk.count, 1))).squareRoot() > Self.silenceLevel

        // Appends the chunk and, at a pause after enough speech (or at the longest stretch), cuts the stretch off.
        let cut = lock.withLock { () -> [Float]? in
            guard !ended else { return nil }
            samples.append(contentsOf: chunk)
            if loud {
                heardSpeech = true
                silentSamples = 0
            } else {
                silentSamples += chunk.count
            }
            let length = samples.count - stretchStart
            let paused = heardSpeech && silentSamples >= Self.pauseSamples && length >= Self.shortestStretch
            guard paused || length >= Self.longestStretch else {
                // Silence before any speech is dropped, so the next stretch starts near its first word.
                if !heardSpeech, length > Self.rate { stretchStart = samples.count - Self.rate / 4 }
                return nil
            }
            let stretch = heardSpeech ? Array(samples[stretchStart...]) : nil
            stretchStart = samples.count
            heardSpeech = false
            silentSamples = 0
            return stretch
        }
        if let cut { enqueue(cut) }
    }

    /// 16-bit mono PCM WAV.
    static func writeWAV(_ samples: [Float], sampleRate: Int, to url: URL) throws {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let byteCount = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(byteCount))
        data.reserveCapacity(data.count + byteCount)
        for sample in samples {
            append(Int16(max(-1, min(1, sample)) * Float(Int16.max)))
        }
        try data.write(to: url)
    }
}

// MARK: Whisper on this Mac

/// Whisper large-v3-turbo through whisper.cpp's `whisper-cli` (Homebrew's `whisper-cpp`). The model file lives in
/// Ensemble's Application Support folder; one already on the Mac (another app's copy) is used in place of a download.
enum WhisperLocal {
    static let modelName = "ggml-large-v3-turbo-q5_0.bin"
    static let modelSize = "574 MB"
    static let modelURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(modelName)")!

    static var modelsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ensemble/Whisper", isDirectory: true)
    }

    static var ownModel: URL { modelsFolder.appendingPathComponent(modelName) }

    static func cliPath() -> String? {
        ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func brewPath() -> String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Ensemble's own copy, else a copy Spotlight finds elsewhere on the Mac.
    static func modelPath() -> String? {
        if FileManager.default.fileExists(atPath: ownModel.path) { return ownModel.path }
        return spotlightModel()
    }

    private static func spotlightModel() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-name", modelName]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
            .first { $0.hasSuffix("/" + modelName) && FileManager.default.fileExists(atPath: $0) }
    }

    /// Why Whisper cannot run now, or nil when it can.
    static func problem() -> String? {
        if cliPath() == nil { return "Whisper is not installed. Install it in Settings > General > Dictation." }
        if modelPath() == nil { return "The Whisper model is not downloaded. Download it in Settings > General > Dictation." }
        return nil
    }

    static func transcribe(_ file: URL) async throws -> String {
        guard let cli = cliPath(), let model = modelPath() else {
            throw DictationFailure(message: problem() ?? "Whisper is not set up.")
        }
        let language = Locale.current.language.languageCode?.identifier ?? "auto"
        let arguments = ["-m", model, "-f", file.path, "-nt", "-np", "-l", language, "--prompt", DictationVocabulary.prompt]
        let output = try await run(cli, arguments)
        return output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "[BLANK_AUDIO]" }.joined(separator: " ")
    }

    private static func run(_ path: String, _ arguments: [String]) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                process.terminationHandler = { process in
                    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    if process.terminationStatus == 0 {
                        continuation.resume(returning: text)
                    } else {
                        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                            .split(separator: "\n").last.map(String.init) ?? "exit \(process.terminationStatus)"
                        continuation.resume(throwing: DictationFailure(message: "Whisper failed: \(message)"))
                    }
                }
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: DictationFailure(message: "Whisper could not start: \(error.localizedDescription)"))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

// MARK: Cloud services

/// Sends a recording to the chosen cloud service with the user's key and returns the text.
enum CloudTranscriber {
    /// Gemini and OpenRouter get the recording as part of a chat message, with this instruction.
    private static let instruction = "Transcribe this recording word for word. Reply with only the transcript: no "
        + "quotes, labels or notes. Add normal punctuation. " + DictationVocabulary.prompt

    static func problem(for choice: DictationModelChoice) -> String? {
        DictationSecrets.key(for: choice.rawValue) == nil
            ? "Add your \(choice.service) API key in Settings > General > Dictation." : nil
    }

    static func transcribe(_ file: URL, with choice: DictationModelChoice) async throws -> String {
        guard let key = DictationSecrets.key(for: choice.rawValue) else {
            throw DictationFailure(message: problem(for: choice) ?? "No API key.")
        }
        let audio = try Data(contentsOf: file)
        let language = Locale.current.language.languageCode?.identifier
        let request: URLRequest
        switch choice {
        case .openai:
            // GPT-Transcribe takes a list of languages instead of one; it finds the language itself without one.
            request = openAICompatible(base: "https://api.openai.com/v1", model: "gpt-transcribe", key: key,
                                       audio: audio, language: nil)
        case .groq:
            request = openAICompatible(base: "https://api.groq.com/openai/v1", model: "whisper-large-v3-turbo", key: key,
                                       audio: audio, language: language)
        case .gemini:
            // Gemini 3.5 Transcribe, through the Interactions API, with the code words as custom vocabulary.
            var r = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!)
            r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": "models/gemini-3.5-transcribe",
                "input": [["type": "audio", "data": audio.base64EncodedString(), "mime_type": "audio/wav"]],
                "generation_config": ["transcription_config": ["custom_vocabulary": DictationVocabulary.terms]],
            ])
            request = r
        case .openrouter:
            var r = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("Ensemble", forHTTPHeaderField: "X-Title")
            r.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": OpenRouterAudioModels.selected,
                "temperature": 0,
                "messages": [["role": "user", "content": [
                    ["type": "text", "text": instruction],
                    ["type": "input_audio", "input_audio": ["data": audio.base64EncodedString(), "format": "wav"]],
                ]]],
            ])
            request = r
        case .deepgram:
            var components = URLComponents(string: "https://api.deepgram.com/v1/listen")!
            components.queryItems = [URLQueryItem(name: "model", value: "nova-3"), URLQueryItem(name: "smart_format", value: "true")]
                + (language.map { [URLQueryItem(name: "language", value: $0)] } ?? [])
            var r = URLRequest(url: components.url!)
            r.setValue("Token \(key)", forHTTPHeaderField: "Authorization")
            r.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
            r.httpBody = audio
            request = r
        case .elevenlabs:
            var r = multipart(url: "https://api.elevenlabs.io/v1/speech-to-text",
                              fields: [("model_id", "scribe_v3"), ("tag_audio_events", "false")]
                                  + (language.map { [("language_code", $0)] } ?? []),
                              audio: audio)
            r.setValue(key, forHTTPHeaderField: "xi-api-key")
            request = r
        case .apple, .whisper:
            throw DictationFailure(message: "\(choice.title) is not a cloud service.")
        }
        var timed = request
        timed.httpMethod = "POST"
        timed.timeoutInterval = 90
        let (data, response) = try await URLSession.shared.data(for: timed)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status), let text = transcript(from: json, choice: choice) else {
            if status == 401 || status == 403 {
                throw DictationFailure(message: "\(choice.service) refused the API key. Check it in Settings > General > Dictation.")
            }
            throw DictationFailure(message: "\(choice.title) could not transcribe: \(errorMessage(json) ?? "status \(status)")")
        }
        return text
    }

    private static func openAICompatible(base: String, model: String, key: String, audio: Data, language: String?) -> URLRequest {
        var fields = [("model", model), ("response_format", "json"), ("prompt", DictationVocabulary.prompt)]
        if let language { fields.append(("language", language)) }
        var r = multipart(url: base + "/audio/transcriptions", fields: fields, audio: audio)
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return r
    }

    private static func multipart(url: String, fields: [(String, String)], audio: Data) -> URLRequest {
        let boundary = "ensemble-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var r = URLRequest(url: URL(string: url)!)
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        return r
    }

    /// The text out of each service's reply.
    static func transcript(from json: [String: Any]?, choice: DictationModelChoice) -> String? {
        guard let json else { return nil }
        switch choice {
        case .openai, .groq, .elevenlabs:
            return json["text"] as? String
        case .gemini:
            if let text = json["output_text"] as? String { return text }
            let steps = json["steps"] as? [[String: Any]] ?? []
            let texts = steps.flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
                .filter { ($0["type"] as? String ?? "text") == "text" }.compactMap { $0["text"] as? String }
            return texts.isEmpty ? nil : texts.joined()
        case .openrouter:
            let choices = json["choices"] as? [[String: Any]]
            return (choices?.first?["message"] as? [String: Any])?["content"] as? String
        case .deepgram:
            let channels = (json["results"] as? [String: Any])?["channels"] as? [[String: Any]]
            let alternatives = channels?.first?["alternatives"] as? [[String: Any]]
            return alternatives?.first?["transcript"] as? String
        case .apple, .whisper:
            return nil
        }
    }

    private static func errorMessage(_ json: [String: Any]?) -> String? {
        if let error = json?["error"] as? [String: Any], let message = error["message"] as? String { return message }
        if let message = json?["error"] as? String { return message }
        if let detail = json?["detail"] as? [String: Any], let message = detail["message"] as? String { return message }
        if let message = json?["err_msg"] as? String { return message }
        return nil
    }
}

// MARK: OpenRouter's audio models

/// The OpenRouter models that take audio, for the OpenRouter voice model's own model choice. Read live from
/// OpenRouter's model list; the built-in list is used until it arrives, or when OpenRouter cannot be reached.
enum OpenRouterAudioModels {
    struct Model: Hashable, Identifiable {
        let id: String
        let name: String
    }

    static let storageKey = "dictationOpenRouterModel"
    static let defaultID = "google/gemini-2.5-flash"

    static var selected: String { UserDefaults.standard.string(forKey: storageKey) ?? defaultID }

    static let builtIn: [Model] = [
        Model(id: "openai/gpt-audio", name: "OpenAI: GPT Audio"),
        Model(id: "openai/gpt-audio-mini", name: "OpenAI: GPT Audio Mini"),
        Model(id: "google/gemini-2.5-flash", name: "Google: Gemini 2.5 Flash"),
        Model(id: "google/gemini-2.5-flash-lite", name: "Google: Gemini 2.5 Flash Lite"),
        Model(id: "google/gemini-2.5-pro", name: "Google: Gemini 2.5 Pro"),
        Model(id: "mistralai/voxtral-small-24b-2507", name: "Mistral: Voxtral Small 24B"),
    ]

    /// Every model OpenRouter lists with audio input, OpenAI's first, then by maker and name. Routers, batch-only
    /// variants and models without a price are left out.
    static func fetch() async -> [Model]? {
        guard let url = URL(string: "https://openrouter.ai/api/v1/models"),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else { return nil }
        let models = list.compactMap { entry -> Model? in
            guard let id = entry["id"] as? String,
                  let modalities = (entry["architecture"] as? [String: Any])?["input_modalities"] as? [String],
                  modalities.contains("audio"),
                  !id.contains(":batch"), !id.hasPrefix("openrouter/"), !id.hasPrefix("~"),
                  let prompt = ((entry["pricing"] as? [String: Any])?["prompt"] as? String).flatMap(Double.init),
                  prompt >= 0 else { return nil }
            return Model(id: id, name: entry["name"] as? String ?? id)
        }
        guard !models.isEmpty else { return nil }
        return models.sorted { a, b in
            let aOpenAI = a.id.hasPrefix("openai/"), bOpenAI = b.id.hasPrefix("openai/")
            if aOpenAI != bOpenAI { return aOpenAI }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
