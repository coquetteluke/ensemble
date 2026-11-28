import Foundation
import AVFoundation
import EnsembleKit

/// Which model turns dictation into text (Settings > General > Dictation).
enum DictationModelChoice: String, CaseIterable, Identifiable {
    /// Apple's on-device speech model: text appears while you speak.
    case apple
    /// Whisper large-v3-turbo through whisper.cpp on this Mac: text appears when you stop.
    case whisper
    /// OpenAI's gpt-4o-transcribe: text appears when you stop.
    case openai

    static let storageKey = "dictationModel"

    var id: String { rawValue }

    static var current: DictationModelChoice {
        UserDefaults.standard.string(forKey: storageKey).flatMap(DictationModelChoice.init(rawValue:)) ?? .apple
    }

    var title: String {
        switch self {
        case .apple: "Apple, on this Mac"
        case .whisper: "Whisper, on this Mac"
        case .openai: "OpenAI"
        }
    }

    var detail: String {
        switch self {
        case .apple: "Text appears as you speak. Free and private."
        case .whisper: "More accurate with code words and names. Text appears when you stop. Free and private."
        case .openai: "The most accurate. Text appears when you stop. Uses your OpenAI API key; audio goes to OpenAI."
        }
    }

    var symbol: String {
        switch self {
        case .apple: "apple.logo"
        case .whisper: "waveform"
        case .openai: "cloud"
        }
    }
}

/// Words the transcriber is told to expect, so code terms come out spelled the way a programmer writes them.
enum DictationVocabulary {
    static let prompt = "A developer talking to an AI coding agent about their code: Swift, SwiftUI, Xcode, GitHub, "
        + "commit, push, pull request, README, JSON, API, CLI, npm, macOS, iOS, Ensemble, OpenCode, Claude, Gemini."
}

/// Dictation that records first and turns the whole recording into text when you stop (Whisper and OpenAI). The
/// microphone's audio is converted to 16 kHz mono as it arrives and kept in memory; on stop it is written to a WAV
/// file in the temporary folder, handed to `transcribe`, and the file is removed.
final class RecordingDictationEngine: DictationBackend, @unchecked Sendable {
    typealias Transcribe = @Sendable (URL) async throws -> String

    private let transcribe: Transcribe
    private let audio = AVAudioEngine()
    private let lock = NSLock()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private var lastLevelTime: TimeInterval = 0
    private var work: Task<Void, Never>?
    private var ended = false
    private var onText: (@Sendable (String, Bool) -> Void)?
    private var onEnd: (@Sendable (String?) -> Void)?

    var waitsForText: Bool { true }

    init(transcribe: @escaping Transcribe) {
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
    }

    func finish() {
        stopAudio()
        let recorded = lock.withLock { samples }
        // Under a third of a second is a click on the button, not speech.
        guard recorded.count > 5_000 else {
            endOnce(nil)
            return
        }
        let transcribe = self.transcribe
        work = Task { [weak self] in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("ensemble-dictation-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                try Self.writeWAV(recorded, sampleRate: 16_000, to: file)
                let text = try await transcribe(file)
                guard !Task.isCancelled, let self else { return }
                let deliver = self.lock.withLock { self.onText }
                deliver?(text.trimmingCharacters(in: .whitespacesAndNewlines), false)
                self.endOnce(nil)
            } catch is CancellationError {
                self?.endOnce(nil)
            } catch let failure as DictationFailure {
                self?.endOnce(failure.message)
            } catch {
                self?.endOnce("Dictation could not be turned into text: \(error.localizedDescription)")
            }
        }
    }

    func cancel() {
        stopAudio()
        work?.cancel()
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
        lock.withLock { samples.append(contentsOf: chunk) }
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

// MARK: OpenAI

/// OpenAI's transcription endpoint with gpt-4o-transcribe.
enum OpenAITranscriber {
    static let model = "gpt-4o-transcribe"

    static func problem() -> String? {
        DictationSecrets.openAIKey() == nil ? "Add your OpenAI API key in Settings > General > Dictation." : nil
    }

    static func transcribe(_ file: URL) async throws -> String {
        guard let key = DictationSecrets.openAIKey() else {
            throw DictationFailure(message: problem() ?? "No OpenAI key.")
        }
        let boundary = "ensemble-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        field("prompt", DictationVocabulary.prompt)
        if let language = Locale.current.language.languageCode?.identifier { field("language", language) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(try Data(contentsOf: file))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        struct Reply: Decodable {
            struct Problem: Decodable { let message: String }
            let text: String?
            let error: Problem?
        }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        guard status == 200, let text = reply?.text else {
            let message = reply?.error?.message ?? "status \(status)"
            throw DictationFailure(message: status == 401 ? "OpenAI refused the API key. Check it in Settings > General > Dictation."
                                                          : "OpenAI could not transcribe: \(message)")
        }
        return text
    }
}
