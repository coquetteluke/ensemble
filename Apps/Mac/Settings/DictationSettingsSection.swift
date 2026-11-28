import SwiftUI
import AppKit
import EnsembleKit

/// Settings > General > Dictation: which model turns speech into text, and what that model needs (Apple's model
/// downloaded, Whisper installed with its model, or an OpenAI key).
struct DictationSettingsSection: View {
    @AppStorage(DictationModelChoice.storageKey) private var choiceRaw = DictationModelChoice.apple.rawValue
    @State private var setup = DictationSetup()
    @State private var key = ""
    @Environment(\.theme) private var theme

    private var choice: DictationModelChoice { DictationModelChoice(rawValue: choiceRaw) ?? .apple }

    var body: some View {
        Section {
            SettingsPicker("Voice model", selection: $choiceRaw, options: DictationModelChoice.allCases.map {
                SettingsOption(value: $0.rawValue, title: $0.title, detail: $0.detail, symbol: $0.symbol)
            }, menuWidth: 340)
            switch choice {
            case .apple: appleRows
            case .whisper: whisperRows
            default: cloudRows
            }
        } header: {
            Text("Dictation")
        } footer: {
            Text(choice.detail)
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
        }
        .task(id: choiceRaw) { await setup.refresh() }
    }

    // MARK: Apple

    @ViewBuilder private var appleRows: some View {
        LabeledContent {
            if setup.appleWorking {
                ProgressView().controlSize(.small)
            } else if setup.appleInstalled {
                Text("Ready").foregroundStyle(theme.textSecondary)
            } else {
                Button("Download") { Task { await setup.downloadApple() } }
            }
        } label: {
            statusLabel("Speech model", detail: setup.appleProblem ?? "Downloaded once from Apple, then works offline.",
                        problem: setup.appleProblem != nil)
        }
    }

    // MARK: Whisper

    @ViewBuilder private var whisperRows: some View {
        LabeledContent {
            if setup.installingWhisper {
                ProgressView().controlSize(.small)
            } else if setup.whisperCLI != nil {
                Text("Installed").foregroundStyle(theme.textSecondary)
            } else if WhisperLocal.brewPath() != nil {
                Button("Install") { Task { await setup.installWhisper() } }
            } else {
                Button("Get Homebrew") { NSWorkspace.shared.open(URL(string: "https://brew.sh")!) }
            }
        } label: {
            statusLabel("whisper.cpp", detail: setup.whisperProblem ?? (setup.whisperCLI == nil
                        ? "Installs with Homebrew (brew install whisper-cpp)." : setup.whisperCLI!),
                        problem: setup.whisperProblem != nil)
        }
        LabeledContent {
            if let progress = setup.modelProgress {
                HStack(spacing: theme.z(8)) {
                    ProgressView(value: progress).frame(width: theme.z(120))
                    Button("Cancel") { setup.cancelModelDownload() }
                }
            } else if setup.whisperModel != nil {
                Text("Ready").foregroundStyle(theme.textSecondary)
            } else {
                Button("Download \(WhisperLocal.modelSize)") { setup.downloadModel() }
            }
        } label: {
            statusLabel("Model: large-v3-turbo", detail: setup.modelProblem ?? setup.whisperModel.map(Format.abbreviatedPath)
                        ?? "Downloaded once from Hugging Face.", problem: setup.modelProblem != nil)
        }
    }

    // MARK: Cloud services

    @ViewBuilder private var cloudRows: some View {
        let saved = setup.hasKey(choice)
        if choice == .openrouter {
            OpenRouterModelPicker(setup: setup)
        }
        LabeledContent {
            HStack(spacing: theme.z(8)) {
                InputField(saved ? "Saved. Paste a new key to replace it" : choice.keyPlaceholder, text: $key, secure: true)
                    .frame(maxWidth: theme.z(240))
                Button("Save") {
                    setup.saveKey(key, for: choice)
                    key = ""
                }
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if saved {
                    Button("Remove") { setup.saveKey(nil, for: choice) }
                } else if let page = choice.keyPage {
                    Button("Get a key") { NSWorkspace.shared.open(page) }
                }
            }
        } label: {
            statusLabel("\(choice.service) API key", detail: setup.keyProblem ?? (saved
                        ? "Saved in your keychain. Audio goes to \(choice.title) when you stop talking."
                        : "Ensemble keeps it in your keychain."),
                        problem: setup.keyProblem != nil)
        }
    }

    private func statusLabel(_ title: String, detail: String, problem: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail)
                .font(theme.font(size: 11.5))
                .foregroundStyle(problem ? theme.warning : theme.textTertiary)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }
}

/// What each voice model needs, checked and set up from the Dictation section.
@Observable @MainActor
final class DictationSetup {
    var appleInstalled = false
    var appleWorking = false
    var appleProblem: String?
    var whisperCLI: String?
    var whisperModel: String?
    var installingWhisper = false
    var whisperProblem: String?
    var modelProgress: Double?
    var modelProblem: String?
    /// The cloud services that have a saved key.
    var savedKeys: Set<String> = []
    /// OpenRouter's models that take audio (the built-in list until OpenRouter's own arrives).
    var openRouterModels = OpenRouterAudioModels.builtIn
    @ObservationIgnored private var fetchedOpenRouter = false
    var keyProblem: String?
    @ObservationIgnored private var download: URLSessionDownloadTask?
    @ObservationIgnored private var observation: NSKeyValueObservation?

    func refresh() async {
        whisperCLI = WhisperLocal.cliPath()
        savedKeys = Set(DictationModelChoice.cloud.map(\.rawValue).filter { DictationSecrets.key(for: $0) != nil })
        if DictationModelChoice.current == .openrouter, !fetchedOpenRouter, let models = await OpenRouterAudioModels.fetch() {
            fetchedOpenRouter = true
            openRouterModels = models
        }
        let model = await Task.detached { WhisperLocal.modelPath() }.value
        whisperModel = model
        appleInstalled = await DictationEngines.modelInstalled()
    }

    func downloadApple() async {
        appleWorking = true
        appleProblem = nil
        do {
            if try await DictationEngines.prepareModel() == false {
                appleProblem = "This Mac has no Apple speech model for your language; the older recogniser is used."
            }
        } catch {
            appleProblem = "The download failed: \(error.localizedDescription)"
        }
        appleWorking = false
        appleInstalled = await DictationEngines.modelInstalled()
    }

    func installWhisper() async {
        guard let brew = WhisperLocal.brewPath() else { return }
        installingWhisper = true
        whisperProblem = nil
        let failure = await Task.detached { () -> String? in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: brew)
            process.arguments = ["install", "whisper-cpp"]
            var environment = ProcessInfo.processInfo.environment
            environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            process.environment = environment
            let err = Pipe()
            process.standardError = err
            process.standardOutput = FileHandle.nullDevice
            do { try process.run() } catch { return error.localizedDescription }
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return process.terminationStatus == 0 ? nil : (message.split(separator: "\n").last.map(String.init) ?? "brew failed")
        }.value
        installingWhisper = false
        whisperProblem = failure.map { "The install failed: \($0)" }
        whisperCLI = WhisperLocal.cliPath()
    }

    func downloadModel() {
        modelProblem = nil
        modelProgress = 0
        let destination = WhisperLocal.ownModel
        let task = URLSession.shared.downloadTask(with: WhisperLocal.modelURL) { [weak self] location, response, error in
            var problem: String?
            if let error {
                problem = (error as NSError).code == NSURLErrorCancelled ? nil : "The download failed: \(error.localizedDescription)"
            } else if let location, (response as? HTTPURLResponse)?.statusCode == 200 {
                do {
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: location, to: destination)
                } catch {
                    problem = "The model could not be saved: \(error.localizedDescription)"
                }
            } else {
                problem = "The download failed (status \((response as? HTTPURLResponse)?.statusCode ?? 0))."
            }
            Task { @MainActor in
                self?.modelProgress = nil
                self?.modelProblem = problem
                self?.observation = nil
                self?.download = nil
                self?.whisperModel = WhisperLocal.modelPath()
            }
        }
        observation = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor in if self?.download != nil { self?.modelProgress = fraction } }
        }
        download = task
        task.resume()
    }

    func cancelModelDownload() {
        download?.cancel()
    }

    func hasKey(_ choice: DictationModelChoice) -> Bool { savedKeys.contains(choice.rawValue) }

    func saveKey(_ key: String?, for choice: DictationModelChoice) {
        do {
            try DictationSecrets.setKey(key, for: choice.rawValue)
            keyProblem = nil
        } catch {
            keyProblem = error.localizedDescription
        }
        if DictationSecrets.key(for: choice.rawValue) != nil {
            savedKeys.insert(choice.rawValue)
        } else {
            savedKeys.remove(choice.rawValue)
        }
    }
}

/// The model the OpenRouter voice model sends the recording to.
struct OpenRouterModelPicker: View {
    let setup: DictationSetup
    @AppStorage(OpenRouterAudioModels.storageKey) private var model = OpenRouterAudioModels.defaultID

    var body: some View {
        let models = setup.openRouterModels
        // A model chosen earlier that the list no longer has stays shown, so the row never reads blank.
        let options = (models.contains { $0.id == model } ? models : [OpenRouterAudioModels.Model(id: model, name: model)] + models)
        SettingsPicker("Model", selection: $model, options: options.map {
            SettingsOption(value: $0.id, title: $0.name, detail: $0.id)
        }, menuWidth: 340)
    }
}
