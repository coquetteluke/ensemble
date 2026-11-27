import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of the fit check and the default model per folder, dark and light at the requested zoom:
/// - `model-fit-bar-*`: the bar above the message box for each problem (no tool calling, a picture the model cannot
///   read, a conversation longer than the model's window, with a message typed and with none), for a model switch the
///   rules held back, without a model to offer instead, and in a narrow pane where the buttons go under the sentence.
/// - `model-fit-new-session-*`: the new session page with a folder's default ticked, with the box unticked, and with
///   a model that cannot work as an agent.
/// - `model-fit-folder-defaults-*`: Settings' list of folder defaults, and the empty list.
/// It also prints one check line: picking a model without tools is held back until "Switch anyway".
/// Sample data only: the folder defaults live in memory. Called from `SnapshotRenderer.run`.
@MainActor
enum ModelFitSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat) -> [String] {
        var written: [String] = []
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"
        let picture = TranscriptParitySnapshots.samplePictures().first

        // The session is on a model that cannot use tools.
        let noTools = makeStore(sessionModel: qwenBase.ref)
        // A picture waits to be sent to a model that reads text only.
        let pictures = makeStore(sessionModel: qwen.ref)
        let picturesWindow = WindowState()
        picturesWindow.attachments[PreviewData.mainSessionID] = picture.map { [$0] } ?? []
        // The conversation outgrew the model's window.
        let tooLong = makeStore(sessionModel: qwen.ref, usedTokens: 46_200)
        // A model without tools was picked in a session on Opus: nothing changed yet.
        let heldBack = makeStore(sessionModel: opus.ref)
        // The only other models have the same problem and the default is the model itself.
        let alone = makeStore(sessionModel: qwenBase.ref, models: [qwenBase, qwenSmallBase], defaultModel: qwenBase.ref)
        run { _ = await heldBack.requestModelChange(qwenBase.ref, for: PreviewData.mainSessionID) }

        // The new session page: a folder with its own default, the same folder with another model picked, and a model
        // that cannot work as an agent.
        let page = makeStore(sessionModel: opus.ref)
        page.folderRules.setDefaultModel(qwen.ref, for: notesFolder)

        // Settings: three folders, one whose model is no longer listed.
        let listed = makeStore(sessionModel: opus.ref)
        listed.folderRules.setDefaultModel(qwen.ref, for: notesFolder)
        listed.folderRules.setDefaultModel(ModelRef(providerID: "antigravity", id: "gemini-4-carbon"), for: "/Users/sam/Projects/space-game")
        listed.folderRules.setDefaultModel(ModelRef(providerID: "ollama", id: "llama3.3:70b"), for: "/Users/sam/Projects/widgets")
        let empty = makeStore(sessionModel: opus.ref)

        for scheme in [ColorScheme.dark, .light] {
            let tone = (scheme == .dark ? "dark" : "light") + suffix
            written += save("model-fit-bar-no-tools-\(tone)", to: directory, width: 832, zoom: zoom, scheme: scheme) {
                ComposerWithBar(store: noTools, window: WindowState(), draft: "Rename the upload step and run the tests")
            }
            written += save("model-fit-bar-pictures-\(tone)", to: directory, width: 832, zoom: zoom, scheme: scheme) {
                ComposerWithBar(store: pictures, window: picturesWindow, draft: "Why is the header cut off here?")
            }
            written += save("model-fit-bar-too-long-\(tone)", to: directory, width: 832, zoom: zoom, scheme: scheme) {
                ComposerWithBar(store: tooLong, window: WindowState(), draft: "Now do the same for the settings page")
            }
            // The same with nothing typed yet: there is nothing to send anyway.
            written += save("model-fit-bar-too-long-empty-\(tone)", to: directory, width: 832, zoom: zoom, scheme: scheme) {
                ComposerWithBar(store: tooLong, window: WindowState(), draft: "")
            }
            written += save("model-fit-bar-switch-\(tone)", to: directory, width: 832, zoom: zoom, scheme: scheme) {
                ComposerWithBar(store: heldBack, window: WindowState(), draft: "Add a retry to the upload step")
            }
            written += save("model-fit-bar-no-alternative-\(tone)", to: directory, width: 832, zoom: zoom, scheme: scheme) {
                ComposerWithBar(store: alone, window: WindowState(), draft: "Explain what this function does")
            }
            // A split pane: the buttons go under the sentence.
            written += save("model-fit-bar-narrow-\(tone)", to: directory, width: 400, zoom: zoom, scheme: scheme) {
                VStack(spacing: 0) {
                    BarOnly(store: heldBack, window: WindowState())
                    BarOnly(store: pictures, window: picturesWindow)
                    BarOnly(store: noTools, window: WindowState())
                }
                .padding(16)
            }
            written += save("model-fit-new-session-default-\(tone)", to: directory, width: 900, zoom: zoom, scheme: scheme) {
                NewSessionPage(store: page, window: WindowState(), initialDirectory: notesFolder)
                    .frame(height: 420)
            }
            written += save("model-fit-new-session-other-model-\(tone)", to: directory, width: 900, zoom: zoom, scheme: scheme) {
                NewSessionPage(store: page, window: WindowState(), initialDirectory: notesFolder, initialModel: opus.ref)
                    .frame(height: 420)
            }
            written += save("model-fit-new-session-no-tools-\(tone)", to: directory, width: 900, zoom: zoom, scheme: scheme) {
                NewSessionPage(store: page, window: WindowState(), initialDirectory: notesFolder, initialModel: qwenBase.ref)
                    .frame(height: 420)
            }
            // The row at a width where the long label does not fit: it reads "Folder default".
            written += save("model-fit-new-session-narrow-\(tone)", to: directory, width: 600, zoom: zoom, scheme: scheme) {
                NewSessionPage(store: page, window: WindowState(), initialDirectory: notesFolder)
                    .frame(height: 420)
            }
            for (name, store, height) in [("model-fit-folder-defaults", listed, 430.0), ("model-fit-folder-defaults-empty", empty, 250.0)] {
                let form = Form { FolderDefaultsSection(store: store) }
                    .settingsControls()
                    .zoomedForm()
                    .padding(24)
                    .frame(maxHeight: .infinity, alignment: .top)
                if let path = capture(form, size: CGSize(width: 728, height: height), zoom: zoom, scheme: scheme,
                                      to: directory.appendingPathComponent("\(name)-\(tone).png")) {
                    written.append(path)
                }
            }
        }
        check()
        print("Rendered \(written.count) model fit snapshots:")
        for path in written { print(path) }
        return written
    }

    // MARK: Checks

    /// Picking a model through the composer's own path (`ModelSwitcher`), against a preview store: a model without
    /// tools is held back with the session unchanged, "Switch anyway" makes the switch, and the bar then stays quiet.
    private static func check() {
        let store = makeStore(sessionModel: opus.ref)
        let window = WindowState()
        guard let session = store.session(PreviewData.mainSessionID) else {
            print("Model fit check: no sample session")
            return
        }
        // The model the composer shows: the session's own, or the one staged for the next message while it works.
        func shown() -> ModelRef? { store.effectiveModel(for: session) }
        run { await ModelSwitcher.pick(qwenBase.ref, session: session, store: store, window: window) }
        let held = store.pendingModelSwitch(for: session.id)?.model == qwenBase.ref && shown() == opus.ref
        run { await ModelSwitcher.confirm(session: session, store: store, window: window) }
        let switched = shown() == qwenBase.ref && store.pendingModelSwitch(for: session.id) == nil
        let quiet = store.fitWarnings(forNextMessageIn: session.id).isEmpty
        run { await ModelSwitcher.pick(qwen.ref, session: session, store: store, window: window) }
        let fits = shown() == qwen.ref && store.pendingModelSwitch(for: session.id) == nil
        print("Model fit check: a model without tools is held back \(held), Switch anyway switches \(switched), "
              + "the bar stays quiet after \(quiet), a model that fits switches at once \(fits)")
    }

    /// Runs main-actor work that hops to the preview engine, and waits for it.
    private static func run(_ work: @escaping @MainActor () async -> Void) {
        var done = false
        Task { @MainActor in
            await work()
            done = true
        }
        let deadline = Date().addingTimeInterval(5)
        while !done, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    // MARK: Samples (the models on this Mac on 2026-11-27 with the facts the engine reports, and three cloud models)

    static let notesFolder = "/Users/sam/Projects/notes"

    static let qwenBase = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b-base"), name: "qwen2.5-coder:7b-base",
                                    providerName: "Ollama", contextLimit: 32_768, supportsTools: false, inputKinds: ["text"])
    static let qwenSmallBase = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:3b-base"), name: "qwen2.5-coder:3b-base",
                                         providerName: "Ollama", contextLimit: 32_768, supportsTools: false, inputKinds: ["text"])
    static let qwen = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"), name: "qwen2.5-coder:7b",
                                providerName: "Ollama", contextLimit: 32_768, supportsTools: true, inputKinds: ["text"])
    static let gemma = ModelInfo(ref: ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it"), name: "Gemma 4 12B Instruct",
                                 providerName: "LM Studio", contextLimit: 16_384, supportsTools: true, inputKinds: ["text", "image"])
    static let opus = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "opus"), name: "Opus 5.5",
                                providerName: "Claude (your subscription)", contextLimit: 1_000_000, supportsTools: true,
                                inputKinds: ["text", "image"])
    static let sonnet = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "sonnet"), name: "Sonnet 5.5",
                                  providerName: "Claude (your subscription)", contextLimit: 1_000_000, supportsTools: true,
                                  inputKinds: ["text", "image"])
    static let carbon = ModelInfo(ref: ModelRef(providerID: "antigravity", id: "gemini-4-carbon"), name: "Gemini 4 Carbon",
                                  providerName: "Gemini (your Google AI subscription)", contextLimit: 1_048_576, supportsTools: true,
                                  inputKinds: ["text", "image"])

    /// A preview store whose main session runs `sessionModel`, with Opus as the app's default model.
    private static func makeStore(sessionModel: ModelRef, usedTokens: Int? = nil, models: [ModelInfo]? = nil,
                                  defaultModel: ModelRef? = nil) -> SessionStore {
        var seed = PreviewData.seed()
        seed.models = models ?? [opus, sonnet, carbon, qwenSmallBase, qwen, qwenBase, gemma]
        if let index = seed.sessions.firstIndex(where: { $0.id == PreviewData.mainSessionID }) { seed.sessions[index].model = sessionModel }
        // Idle with nothing open, so the message box is the plain one.
        seed.activities[PreviewData.mainSessionID] = .idle
        seed.permissions.removeAll { $0.sessionID == PreviewData.mainSessionID }
        if let usedTokens {
            seed.contexts[PreviewData.mainSessionID] = ContextBreakdown(usedTokens: usedTokens, limitTokens: 32_768, categories: [])
        } else {
            // Unknown, as before the first turn: the sample's own numbers would read as a long conversation.
            seed.contexts[PreviewData.mainSessionID] = nil
        }
        let store = SessionStore(engine: PreviewEngine(seed: seed, delayScale: 0.01))
        store.seed(seed)
        store.defaultModel = defaultModel ?? opus.ref
        return store
    }

    // MARK: Drawing

    /// The bar where the app shows it: above the message box, in the composer's column.
    private struct ComposerWithBar: View {
        let store: SessionStore
        let window: WindowState
        let draft: String

        init(store: SessionStore, window: WindowState, draft: String) {
            self.store = store
            self.window = window
            self.draft = draft
            // The bar reads the draft the window holds, as in the app.
            window.drafts[PreviewData.mainSessionID] = draft
        }

        var body: some View {
            if let session = store.session(PreviewData.mainSessionID) {
                VStack(spacing: 0) {
                    ModelFitBarHost(store: store, session: session, window: window)
                    ComposerView(store: store, session: session, window: window, snapshotDraft: draft)
                }
                .padding(24)
            }
        }
    }

    private struct BarOnly: View {
        let store: SessionStore
        let window: WindowState

        var body: some View {
            if let session = store.session(PreviewData.mainSessionID) {
                ModelFitBarHost(store: store, session: session, window: window)
            }
        }
    }

    private static func save<V: View>(_ name: String, to directory: URL, width: CGFloat, zoom: CGFloat, scheme: ColorScheme,
                                      @ViewBuilder _ view: () -> V) -> [String] {
        let w = width * zoom
        let content = Canvas(width: w) { view() }
            .ensembleTheme()
            .environment(\.colorScheme, scheme)
            .environment(\.isSnapshot, true)
            .environment(\.zoom, zoom)
            .environment(SnapshotRenderer.power)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: w, height: nil)
        guard let image = renderer.cgImage else {
            print("Failed to render \(name)")
            return []
        }
        let url = directory.appendingPathComponent(name + ".png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return [] }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? [url.path] : []
    }

    private struct Canvas<Content: View>: View {
        let width: CGFloat
        @ViewBuilder let content: Content
        @Environment(\.theme) private var theme

        var body: some View {
            content
                .frame(width: width, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .background(theme.background)
        }
    }

    /// Draws a settings form in a window that is never shown, so its rows and buttons render as in the app.
    private static func capture<V: View>(_ view: V, size: CGSize, zoom: CGFloat, scheme: ColorScheme, to url: URL) -> String? {
        let scaled = CGSize(width: size.width * zoom, height: size.height * zoom)
        let root = SettingsBackdrop { view }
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
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        window.close()
        guard let image = rep.cgImage,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? url.path : nil
    }

    /// The Settings page's background and text colour behind a lone section.
    private struct SettingsBackdrop<Content: View>: View {
        @ViewBuilder let content: Content
        @Environment(\.theme) private var theme

        var body: some View {
            content
                .foregroundStyle(theme.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(theme.background)
        }
    }
}
