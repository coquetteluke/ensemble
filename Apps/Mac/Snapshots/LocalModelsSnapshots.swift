import SwiftUI
import AppKit
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of Settings > Local models, dark and light at the requested zoom: nothing installed; Ollama running with
/// three models (one without tool calling, one with a small context) and LM Studio installed but not running; a
/// model that nearly fills a 16 GB Mac while LM Studio's models are not listed by the engine yet; llama.cpp found on
/// its usual port and not yet in OpenCode's config; servers added by hand (tested and untested models, an entry that
/// no longer lists every model, one that does not answer, a server that asks for a key); the entry to paste when
/// OpenCode's config has comments; Ollama's copy with a 32k context; and LM Studio running with only its embedding
/// model while the engine still lists a model it no longer has. Then the Escape checks for text fields in
/// Settings. Sample data only: no runtime is asked, started or changed, and no config is written. Called from
/// `SnapshotRenderer.run`.
@MainActor
enum LocalModelsSnapshots {
    /// The memory the page compares model sizes with, so the pictures do not depend on the Mac that draws them.
    static let sixteenGB: UInt64 = 17_179_869_184

    @discardableResult
    static func render(to directory: URL, zoom: CGFloat) -> [String] {
        var written: [String] = []
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"
        // A fixed name: the page's chosen section is kept here, never in the app's own settings.
        let defaults = UserDefaults(suiteName: "ensemble-local-models-snapshots") ?? .standard
        defaults.set(SettingsSection.localModels.rawValue, forKey: CustomizationsFocus.tabKey)
        let cases: [(name: String, center: LocalModelsCenter, engine: [ModelInfo], form: (address: String, name: String), height: CGFloat)] = [
            ("nothing-installed", LocalModelSamples.center(LocalModelSamples.nothingInstalled), [], ("", ""), 940),
            ("running", LocalModelSamples.center(), LocalModelSamples.engineModels, ("", ""), 1060),
            ("big-model", LocalModelSamples.center(bigModelStatuses), [LocalModelSamples.engineModels[0], LocalModelSamples.mistralInfo],
             ("", ""), 960),
            ("found", foundCenter, LocalModelSamples.engineModels, ("", ""), 1240),
            ("added", addedCenter, [LocalModelSamples.engineModels[0]] + LocalModelSamples.macMiniEngineModels,
             ("http://10.0.0.8:1337", "Jan on the desk"), 1300),
            ("config-problem", configProblemCenter, [], ("", ""), 1360),
            ("ollama-copy", ollamaCopyCenter, [0, 2, 3].map { LocalModelSamples.engineModels[$0] }, ("", ""), 1000),
            // LM Studio started with only its embedding model, while the engine still lists a model it no longer has.
            ("lmstudio-embedding", LocalModelSamples.center([LocalModelSamples.ollamaRunning, LocalModelSamples.lmStudioEmbeddingOnly]),
             LocalModelSamples.engineModels, ("", ""), 1180),
        ]
        for item in cases {
            var seed = PreviewData.seed()
            seed.models += item.engine
            let store = SessionStore(engine: PreviewEngine(seed: seed))
            store.seed(seed)
            store.watchLocalModels(item.center)
            for scheme in [ColorScheme.dark, .light] {
                let tone = scheme == .dark ? "dark" : "light"
                let page = SettingsPage(store: store, onClose: {}, localModelsMemory: sixteenGB, localModelsAddForm: item.form)
                    .defaultAppStorage(defaults)
                let url = directory.appendingPathComponent("local-models-\(item.name)-\(tone)\(suffix).png")
                if let path = capture(page, size: CGSize(width: 1100, height: item.height), zoom: zoom, scheme: scheme, to: url) {
                    written.append(path)
                }
            }
        }
        defaults.set(SettingsSection.general.rawValue, forKey: CustomizationsFocus.tabKey)
        print("Rendered \(written.count) local models snapshots:")
        for path in written { print(path) }
        checkEscapeRule()
        checkEscapeOnPage()
        if ProcessInfo.processInfo.environment["ENSEMBLE_CHECK_TRANSPORT_SECURITY"] == "1" { checkTransportSecurity() }
        return written
    }

    // MARK: App Transport Security

    /// Which kinds of local address macOS lets this app ask over plain HTTP, with the app's own Info.plist: a server
    /// on a name may be refused before anything is sent (`URLError.appTransportSecurityRequiresSecureConnection`),
    /// which the probe reports as its own state. Only with `ENSEMBLE_CHECK_TRANSPORT_SECURITY=1`, because a name that
    /// is not refused is then looked up (made-up names on port 9, nothing listens).
    private static func checkTransportSecurity() {
        let hosts = ["127.0.0.1", "localhost", "ensemble-check", "ensemble-check.local", "ensemble-check.localhost",
                     "ensemble-check.home.arpa", "ensemble-check.internal", "ensemble-check.tail0000.ts.net"]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 3
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var results: [String] = []
        for host in hosts {
            guard let url = URL(string: "http://\(host):9/v1/models") else { continue }
            let answer = TransportAnswer()
            session.dataTask(with: url) { _, _, error in
                answer.finish((error as? URLError)?.code.rawValue)
            }.resume()
            let deadline = Date().addingTimeInterval(5)
            while !answer.isDone, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let code = answer.code
            let blocked = code == URLError.appTransportSecurityRequiresSecureConnection.rawValue
            results.append("\(host) blocked \(blocked) (error \(code.map(String.init) ?? "none"))")
        }
        print("Transport security check: " + results.joined(separator: ", "))
    }

    /// Ollama running, LM Studio stopped with the model the engine still remembers, and llama.cpp's server found on
    /// its usual port, which OpenCode does not know yet.
    private static var foundCenter: LocalModelsCenter {
        .fixed([LocalModelSamples.ollamaRunning, LocalModelSamples.lmStudioStopped, LocalModelSamples.llamaCppFound], configEntries: [:])
    }

    /// Ollama running with the coder model, LM Studio not installed, a server added by hand on another Mac (one model
    /// tested, one not, one newer than its entry in OpenCode's config), an added server that does not answer, and the
    /// form after a server that asks for a key.
    private static var addedCenter: LocalModelsCenter {
        let ollama = LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"), models: [LocalModelSamples.coder],
                                       defaultContext: 32768)
        return .fixed([ollama, LocalServerStatus(server: LocalServer(.lmStudio), state: .notInstalled), LocalModelSamples.macMini,
                       LocalModelSamples.studioAway],
                      notices: [LocalModelsCenter.addKey: .problem("10.0.0.8:1337 asks for a key. Ensemble cannot send keys to local servers yet, so it was not added.")],
                      configEntries: LocalModelSamples.macMiniEntry, toolTests: [LocalModelSamples.macMiniTest])
    }

    /// A server added while OpenCode's config has comments: the entry to paste, and the form's own line.
    private static var configProblemCenter: LocalModelsCenter {
        var mini = LocalModelSamples.macMini
        mini.models = Array(mini.models.prefix(1))
        let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/opencode/opencode.jsonc")
        let problem = OpenCodeProviderConfig.Problem.commentedFileInUse(file)
        return .fixed([LocalServerStatus(server: LocalServer(.ollama), state: .notInstalled),
                       LocalServerStatus(server: LocalServer(.lmStudio), state: .notInstalled), mini],
                      notices: [mini.id: .problem(problem.sentence, snippet: LocalModelSamples.macMiniSnippet),
                                LocalModelsCenter.addKey: .done("Added Mac mini (OpenAI-compatible server, 1 model) to this page. OpenCode's config was not changed: the entry to paste is under Mac mini.")])
    }

    /// Ollama at its 8k setting: the coder model is offered a copy with a 32k context, and a copy of another model was
    /// just made.
    private static var ollamaCopyCenter: LocalModelsCenter {
        let small = LocalModel(serverID: "ollama", modelID: "qwen2.5-coder:7b", family: "qwen2", parameterSize: "7.6B", quantization: "Q4_K_M",
                               format: "gguf", sizeBytes: 4_683_087_561, trainedContext: 32768, runningContext: 8192, tools: .yes, vision: .no)
        var copy = LocalModelSamples.llama
        copy.modelID = "llama3.1:8b-32k"
        copy.name = "llama3.1:8b-32k"
        copy.runningContext = 32768
        let ollama = LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"),
                                       models: [small, LocalModelSamples.llama, copy], defaultContext: 8192)
        return .fixed([ollama, LocalModelSamples.lmStudioStopped],
                      notices: [ModelBilling.key(for: LocalModelSamples.llama.ref):
                                .done("Made llama3.1:8b-32k, the same model with a 32k context. Pick it to use the larger context.")])
    }

    /// Ollama with the coder model and a 15.5 GB model that reads pictures; LM Studio running with a model loaded at
    /// 4k, which the engine has not listed yet.
    private static var bigModelStatuses: [LocalServerStatus] {
        let gemma = LocalModel(serverID: "lmstudio", modelID: "google/gemma-4-12b", name: "Gemma 4 12B", family: "gemma4",
                               parameterSize: "12B", quantization: "Q4_K_M", format: "gguf", sizeBytes: 6_412_000_000,
                               trainedContext: 131_072, runningContext: 4096, loaded: true, tools: .yes, vision: .yes)
        return [
            LocalServerStatus(server: LocalServer(.ollama), state: .running(version: "0.40.17"),
                              models: [LocalModelSamples.coder, LocalModelSamples.mistral], defaultContext: 32768),
            LocalServerStatus(server: LocalServer(.lmStudio), state: .running(version: nil), models: [gemma]),
        ]
    }

    // MARK: Escape in a text field

    /// The rule behind Settings' Back button, with a real AppKit field: Escape while a field has the keyboard only
    /// takes the keyboard out of the field; the next Escape, and any click, go back; other keys change nothing.
    private static func checkEscapeRule() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 10, y: 30, width: 200, height: 24))
        window.contentView?.addSubview(field)
        defer { window.close() }

        window.makeFirstResponder(field)
        let typing = window.firstResponder is NSTextView
        let escape = key(53, "\u{1b}", in: window)
        let fieldKept = SettingsEscape.leaveField(after: escape, in: window) && !(window.firstResponder is NSTextView)
        let nextGoesBack = !SettingsEscape.leaveField(after: escape, in: window)

        window.makeFirstResponder(field)
        let click = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 5, y: 5), modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        let clickGoesBack = !SettingsEscape.leaveField(after: click, in: window) && window.firstResponder is NSTextView
        let otherKeyIgnored = !SettingsEscape.leaveField(after: key(36, "\r", in: window), in: window) && window.firstResponder is NSTextView
        print("Settings Escape check: a field holds the keyboard \(typing), Escape in it only leaves the field \(fieldKept), "
              + "the next Escape goes back \(nextGoesBack), a click on Back goes back \(clickGoesBack), other keys change nothing \(otherKeyIgnored)")
    }

    /// The same on the real Back button and the app's own text field. A window that is never shown is never the key
    /// window, so the key goes the way AppKit sends it to the key window: taken from the queue (which makes it the
    /// current event), then offered as a key equivalent to the window, before the field would see it.
    private static func checkEscapeOnPage() {
        let probe = EscapeProbe()
        let root = EscapeProbeView(probe: probe)
            .ensembleTheme()
            .environment(\.colorScheme, .dark)
        let hosting = NSHostingView(rootView: root)
        let frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        hosting.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        hosting.layoutSubtreeIfNeeded()
        spin(0.4)
        guard let field = firstTextField(in: hosting) else {
            print("Settings Escape page check: no text field found")
            return
        }
        window.makeFirstResponder(field)
        spin(0.2)
        let typing = window.firstResponder is NSTextView
        let firstTaken = pressEscapeAsKeyEquivalent(in: window)
        spin(0.3)
        let stays = probe.closed == 0
        let leftField = !(window.firstResponder is NSTextView)
        let secondTaken = pressEscapeAsKeyEquivalent(in: window)
        spin(0.3)
        let goesBack = probe.closed == 1
        print("Settings Escape page check: the field holds the keyboard \(typing), Back takes Escape before the field \(firstTaken && secondTaken), "
              + "Escape in the field keeps Settings open \(stays), the field gives up the keyboard \(leftField), "
              + "what was typed stays \(probe.text == "typed"), the next Escape goes back \(goesBack)")
    }

    /// Escape as AppKit hands it to the key window: dequeued, so it is `NSApp.currentEvent`, then offered to the window
    /// as a key equivalent. True when something in the window took it.
    private static func pressEscapeAsKeyEquivalent(in window: NSWindow) -> Bool {
        guard let escape = key(53, "\u{1b}", in: window) else { return false }
        NSApp.postEvent(escape, atStart: true)
        guard let event = NSApp.nextEvent(matching: .keyDown, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true) else {
            return false
        }
        return window.performKeyEquivalent(with: event)
    }

    private static func firstTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for subview in view.subviews {
            if let found = firstTextField(in: subview) { return found }
        }
        return nil
    }

    private static func key(_ code: UInt16, _ characters: String, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }

    private static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: Drawing

    private static func capture<V: View>(_ view: V, size: CGSize, zoom: CGFloat, scheme: ColorScheme, to url: URL) -> String? {
        let scaled = CGSize(width: size.width * zoom, height: size.height * zoom)
        let root = view
            .frame(width: scaled.width, height: scaled.height)
            .ensembleTheme()
            .environment(\.zoom, zoom)
            .environment(\.isSnapshot, true)
            .environment(SnapshotRenderer.power)
            .preferredColorScheme(scheme)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = CGRect(origin: .zero, size: scaled)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        window.close()
        guard let image = rep.cgImage,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? url.path : nil
    }
}

/// The end of one request of the transport security check.
private final class TransportAnswer: Sendable {
    private let state = Mutex<(done: Bool, code: Int?)>((false, nil))

    var isDone: Bool { state.withLock { $0.done } }
    var code: Int? { state.withLock { $0.code } }
    func finish(_ code: Int?) { state.withLock { $0 = (true, code) } }
}

/// What the page check counts.
@MainActor
@Observable
private final class EscapeProbe {
    var closed = 0
    var text = "typed"
}

/// Settings' Back button over one of the app's text fields, as a section has them.
private struct EscapeProbeView: View {
    @Bindable var probe: EscapeProbe

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsBackButton { probe.closed += 1 }
            InputField("Server", text: $probe.text)
        }
        .padding(20)
        .frame(width: 320, height: 120, alignment: .topLeading)
        .onExitCommand { _ = SettingsEscape.leaveField(after: NSApp.currentEvent, in: NSApp.keyWindow) }
    }
}
