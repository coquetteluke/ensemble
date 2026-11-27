import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of task routing and generated pictures, dark and light at the requested zoom:
/// - `task-routing-settings-defaults-*`, `-set-*`, `-missing-*`: Settings' task routing table with every task at its
///   default, with a model chosen for each, and with chosen models that are gone.
/// - `task-routing-image-cards-*`: every state of a picture card (asking, asking without "Always", making, saved,
///   saved for free, failed, a model that cannot make pictures, no model, a model that is gone, rejected).
/// - `task-routing-image-transcript-*`: a card in its place in a conversation, under the step that asked for it.
/// - `task-routing-outputs-*`: the side panel's Outputs with two pictures above the changed files.
/// - `task-routing-review-*`: a review of a turn while it runs and once answered, and a reply whose Second opinion asks
///   the routed model in one click.
/// - `task-routing-models-list-*`: Settings' list of models with ready and not set up ones, while loading, and empty.
/// Sample data only: the table and the cards live in memory. Called from `SnapshotRenderer.run`.
@MainActor
enum TaskRoutingSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat) -> [String] {
        var written: [String] = []
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"
        let pictures = TranscriptParitySnapshots.samplePictures()
        let defaults = UserDefaults(suiteName: "ensemble-task-routing-snapshots") ?? .standard
        defaults.removeObject(forKey: SafetyCheckSettings.Key.model)

        let atDefaults = makeStore()
        let chosen = makeStore()
        chosen.taskRouting.setRoute(.model(grok.ref), for: .imageGeneration)
        chosen.taskRouting.setRoute(.model(ModelFitSnapshots.carbon.ref), for: .secondOpinion)
        chosen.taskRouting.setRoute(.model(ModelFitSnapshots.qwen.ref), for: .sessionTitles)
        chosen.taskRouting.setRoute(.model(ModelFitSnapshots.sonnet.ref), for: .commitAndPullRequestText)
        chosen.taskRouting.setRoute(.model(ModelFitSnapshots.gemma.ref), for: .describePictures)
        chosen.taskRouting.setRoute(.model(ModelFitSnapshots.carbon.ref), for: .reviewEachTurn)
        chosen.taskRouting.setImagesPerDay(25)
        let gone = makeStore()
        gone.taskRouting.setRoute(.model(geminiImage.ref), for: .imageGeneration)
        gone.taskRouting.setRoute(.model(ModelRef(providerID: "xai", id: "grok-5")), for: .secondOpinion)
        gone.taskRouting.setRoute(.model(ModelFitSnapshots.qwenBase.ref), for: .reviewEachTurn)

        let outputs = makeStore()
        outputs.generatedImages.replace(savedCards(pictures: pictures))

        // The list of models: some without an account, before the engine answered, and an engine with none.
        var listSeed = PreviewData.seed()
        var noKey = gpt
        noKey.available = false
        listSeed.models = [ModelFitSnapshots.opus, ModelFitSnapshots.carbon, noKey, ModelFitSnapshots.qwen]
        let listed = SessionStore(engine: PreviewEngine(seed: listSeed, delayScale: 0.01))
        listed.seed(listSeed)
        let loading = SessionStore(engine: PreviewEngine(delayScale: 0.01))
        var emptySeed = PreviewData.seed()
        emptySeed.models = []
        let empty = SessionStore(engine: PreviewEngine(seed: emptySeed, delayScale: 0.01))
        run { await empty.start() }
        defer { empty.stopListening() }

        for scheme in [ColorScheme.dark, .light] {
            let tone = (scheme == .dark ? "dark" : "light") + suffix
            for (name, store) in [("defaults", atDefaults), ("set", chosen), ("missing", gone)] {
                let form = Form {
                    TaskRoutingSettingsSection(store: store, billing: billing, defaults: defaults, loadsModels: false)
                }
                .settingsControls()
                .zoomedForm()
                .padding(24)
                .frame(maxHeight: .infinity, alignment: .top)
                if let path = capture(form, size: CGSize(width: 728, height: ["defaults": 700, "set": 800, "missing": 900][name] ?? 900), zoom: zoom, scheme: scheme,
                                      to: directory.appendingPathComponent("task-routing-settings-\(name)-\(tone).png")) {
                    written.append(path)
                }
            }
            written += save("task-routing-image-cards-\(tone)", to: directory, width: 760, zoom: zoom, scheme: scheme) {
                CardStates(cards: allCards(pictures: pictures))
            }
            written += save("task-routing-image-transcript-\(tone)", to: directory, width: 760, zoom: zoom, scheme: scheme) {
                TranscriptWithCard(card: transcriptCard(pictures: pictures))
            }
            if let main = outputs.session(PreviewData.mainSessionID) {
                written += save("task-routing-outputs-\(tone)", to: directory, width: MainView.panelWidth, zoom: zoom, scheme: scheme,
                                padded: false) {
                    ContextPanelView(store: outputs, session: main, remoteControl: .constant(true), topInset: 15)
                        .frame(height: 980 * zoom, alignment: .top)
                        .clipped()
                }
            }
            written += save("task-routing-review-\(tone)", to: directory, width: 760, zoom: zoom, scheme: scheme) {
                ReviewStates()
            }
            let lists = Form {
                ModelListSection(store: listed, folders: ModelCatalog.folders(listed.models, billing: billing), selected: nil)
                ModelListSection(store: loading, folders: [], selected: nil)
                ModelListSection(store: empty, folders: [], selected: nil)
            }
            .settingsControls()
            .zoomedForm()
            .padding(24)
            .frame(maxHeight: .infinity, alignment: .top)
            if let path = capture(lists, size: CGSize(width: 728, height: 620), zoom: zoom, scheme: scheme,
                                  to: directory.appendingPathComponent("task-routing-models-list-\(tone).png")) {
                written.append(path)
            }
        }
        print("Rendered \(written.count) task routing snapshots:")
        for path in written { print(path) }
        if zoom == 1 { checkPopoverEscape() }
        return written
    }

    // MARK: Escape in a conversation's popovers

    /// The open state of a popover in the check below.
    @Observable @MainActor
    final class PopoverFlag {
        var open = true
    }

    /// A popover trigger with `escapeClosesPopover`, as the picture card and the reply's Second opinion use it.
    private struct EscapeProbe: View {
        @Bindable var flag: PopoverFlag

        var body: some View {
            Button("Choose a model") { flag.open.toggle() }
                .escapeClosesPopover($flag.open)
        }
    }

    /// Sends real key events through the app to a view whose popover is open: Escape closes it (and goes no further,
    /// so Session > Stop never sees it), another key leaves it open, and opened again it closes again.
    private static func checkPopoverEscape() {
        let flag = PopoverFlag()
        let hosting = NSHostingView(rootView: EscapeProbe(flag: flag).ensembleTheme())
        hosting.frame = CGRect(x: 0, y: 0, width: 240, height: 60)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                            isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
            spin(0.2)
        }
        spin(0.4)
        press(0, "a")
        let otherKeyLeavesItOpen = flag.open
        press(53, "\u{1B}", .command)
        let commandEscapeLeavesItOpen = flag.open
        press(53, "\u{1B}")
        let escapeClosesIt = !flag.open
        flag.open = true
        spin(0.2)
        press(53, "\u{1B}")
        let reopenedClosesAgain = !flag.open
        window.close()
        print("Popover escape check: Escape closes the open list \(escapeClosesIt), another key leaves it open "
            + "\(otherKeyLeavesItOpen && commandEscapeLeavesItOpen), opened again it closes again \(reopenedClosesAgain)")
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

    // MARK: Samples

    static let grok = ImageModel(ref: ModelRef(providerID: "opencode", id: "grok-imagine-image-2.0"), name: "Grok Imagine Image 2.0",
                                 providerName: "OpenCode", acceptsImages: true, billing: .free)
    static let gptImage = ImageModel(ref: ModelRef(providerID: "openai", id: "gpt-image-2"), name: "GPT Image 2", providerName: "OpenAI",
                                     acceptsImages: true, billing: .apiKey)
    static let geminiImage = ImageModel(ref: ModelRef(providerID: "google", id: "gemini-3-pro-image"), name: "Gemini 3 Pro Image",
                                        providerName: "Google", billing: .apiKey, available: false)
    static let gpt = ModelInfo(ref: ModelRef(providerID: "openai", id: "gpt-5.2"), name: "GPT-5.2", providerName: "OpenAI",
                               contextLimit: 400_000, supportsTools: true, inputKinds: ["text", "image"])

    static let billing: [String: ModelBilling] = [
        "claude-code": .subscription, "antigravity": .subscription, "ollama": .local, "lmstudio": .local, "openai": .apiKey,
    ]

    /// A preview store with the models on this Mac, three cloud models and three image models.
    private static func makeStore() -> SessionStore {
        var seed = PreviewData.seed()
        seed.models = [ModelFitSnapshots.opus, ModelFitSnapshots.sonnet, ModelFitSnapshots.carbon, gpt, ModelFitSnapshots.qwen,
                       ModelFitSnapshots.qwenBase, ModelFitSnapshots.gemma]
        let store = SessionStore(engine: PreviewEngine(seed: seed, delayScale: 0.01))
        store.seed(seed)
        store.taskRouting.imageModels = [grok, gptImage, geminiImage]
        return store
    }

    private static let folder = "/Users/sam/Projects/notes"

    private static func card(_ status: GeneratedImage.Status, model: ImageModel = gptImage, prompt: String, minutesAgo: Double,
                             change: (inout GeneratedImage) -> Void = { _ in }) -> GeneratedImage {
        var image = GeneratedImage(sessionID: PreviewData.mainSessionID, prompt: prompt, model: model.ref, modelName: model.name,
                                   providerName: model.providerName, billing: model.billing, status: status,
                                   created: Date().addingTimeInterval(-minutesAgo * 60))
        change(&image)
        return image
    }

    private static let lighthouse = "A flat illustration of a lighthouse at dusk for the notes app's empty state: soft purple sky, "
        + "warm light from the lamp, calm sea, no text, square."

    private static func savedCards(pictures: [URL]) -> [GeneratedImage] {
        [
            card(.saved, prompt: lighthouse, minutesAgo: 14) {
                $0.path = pictures.first?.path
                $0.format = "PNG"
                $0.byteCount = 1_362_000
                $0.costUSD = 0.04
            },
            card(.saved, model: grok, prompt: "An app icon for a notes app: a folded paper corner on a teal square, flat, no text",
                 minutesAgo: 6) {
                $0.path = pictures.dropFirst(2).first?.path
                $0.format = "PNG"
                $0.byteCount = 412_000
                $0.costUSD = 0
            },
        ]
    }

    static func allCards(pictures: [URL]) -> [GeneratedImage] {
        let saved = savedCards(pictures: pictures)
        return [
            card(.waitingForApproval, prompt: lighthouse, minutesAgo: 1) {
                $0.destination = "\(folder)/Assets/empty-state.png"
                $0.allowsAlways = true
            },
            card(.waitingForApproval, prompt: "A banner for the release notes: three overlapping speech bubbles in the app's colours",
                 minutesAgo: 2) {
                $0.destination = "\(folder)/docs/banner.png"
                $0.alwaysNote = GeneratedImage.claudeOnlyNote
            },
            card(.generating, model: grok, prompt: "A wide hero picture of a desk with a laptop and a notebook, morning light", minutesAgo: 1),
        ] + saved + [
            card(.failed("The provider refused the request: the image model is overloaded. Try again in a minute."),
                 prompt: "A pixel art cat sitting on a stack of books", minutesAgo: 20) {
                $0.canRetry = true
                $0.sentToProvider = true
            },
            card(.failed("GPT Image 2 cannot make images. The model does not support image output."),
                 prompt: "A pixel art cat sitting on a stack of books", minutesAgo: 22) {
                $0.needsAnotherModel = true
            },
            GeneratedImage(sessionID: PreviewData.mainSessionID, prompt: "An illustration of the sync flow for the docs",
                           status: .needsModel, created: Date().addingTimeInterval(-30 * 60)),
            GeneratedImage(sessionID: PreviewData.mainSessionID, prompt: "An illustration of the sync flow for the docs",
                           modelName: "Gemini 3 Pro Image", status: .needsModel, created: Date().addingTimeInterval(-28 * 60)),
            card(.denied, prompt: "A photo of the team at the office", minutesAgo: 40),
        ]
    }

    private static func transcriptCard(pictures: [URL]) -> GeneratedImage {
        var image = savedCards(pictures: pictures)[0]
        image.anchorItemID = "tool-image"
        return image
    }

    // MARK: Drawing

    private struct CardStates: View {
        let cards: [GeneratedImage]
        @Environment(\.theme) private var theme

        var body: some View {
            VStack(alignment: .leading, spacing: theme.z(14)) {
                ForEach(cards) { card in
                    GeneratedImageCardView(image: card)
                }
            }
            .environment(\.transcriptActions, TranscriptActions(imageModels: [grok, gptImage, geminiImage]))
        }
    }

    /// A short conversation: the agent's call to the image tool, the card under it, then the reply.
    private struct TranscriptWithCard: View {
        let card: GeneratedImage

        var body: some View {
            let items: [TranscriptItem] = [
                .user(id: "user-1", text: "The empty state looks bare. Make a picture for it and put it in Assets.",
                      date: Date().addingTimeInterval(-16 * 60)),
                .tool(ToolCallInfo(id: "tool-read", name: "read", title: "Sources/Views/EmptyState.swift", status: .succeeded)),
                .tool(ToolCallInfo(id: "tool-image", name: "mcp__ensemble__generate_image", title: "generate_image",
                                   inputJSON: #"{"prompt": "A flat illustration of a lighthouse at dusk", "path": "Assets/empty-state.png"}"#,
                                   status: .succeeded, outputPreview: "Saved image: /Users/sam/Projects/notes/Assets/empty-state.png")),
                .agentText(id: "reply-1", text: "I made the picture and saved it as `Assets/empty-state.png`. The empty state now shows it above the message.",
                           agentID: nil, streaming: false),
            ]
            TranscriptList(items: items)
                .environment(\.transcriptViewMode, .normal)
                .environment(\.transcriptActions, TranscriptActions(currentSessionID: PreviewData.mainSessionID, generatedImages: [card]))
        }
    }

    /// A review of a turn while it runs and once answered, then a reply whose Second opinion goes to the routed model.
    private struct ReviewStates: View {
        @Environment(\.theme) private var theme

        var body: some View {
            let model = ModelFitSnapshots.carbon
            let loading = SecondOpinion(sessionID: PreviewData.mainSessionID, itemID: "reply-a", replyText: "", model: model.ref,
                                        modelName: model.name, makerName: "Google", kind: .turnReview)
            var answered = SecondOpinion(sessionID: PreviewData.mainSessionID, itemID: "reply-b", replyText: "", model: model.ref,
                                         modelName: model.name, makerName: "Google", kind: .turnReview, status: .answered)
            let parsed = SecondOpinionParser.parse("""
            VERDICT: MIXED
            SUMMARY: The retry works, but the delay grows without a limit and the new test only covers the first retry.
            CONCERNS:
            - UploadQueue.swift: the backoff doubles forever; cap it or a long outage waits hours.
            - UploadQueueTests.swift: no test for giving up after the last attempt.
            """)
            answered.verdict = parsed.verdict
            answered.summary = parsed.summary
            answered.concerns = parsed.concerns
            answered.fullText = parsed.fullText
            let options = SecondOpinionModels.options(from: [ModelFitSnapshots.opus, model, gpt], current: ModelFitSnapshots.opus.ref)
            return VStack(alignment: .leading, spacing: theme.z(16)) {
                SecondOpinionCardView(opinion: loading, onRetry: {}, onDismiss: {})
                SecondOpinionCardView(opinion: answered, onRetry: {}, onDismiss: {})
                AgentTextRow(itemID: "reply-c", text: "The upload retries three times now, with a longer wait each time.",
                             agent: nil, showHeader: false, streaming: false, isLatestReply: true)
                    .environment(\.transcriptActions, TranscriptActions(
                        secondOpinionModels: options, canShowSecondOpinion: true,
                        secondOpinionDefault: options.first { $0.ref == model.ref }))
            }
        }
    }

    private static func save<V: View>(_ name: String, to directory: URL, width: CGFloat, zoom: CGFloat, scheme: ColorScheme,
                                      padded: Bool = true, @ViewBuilder _ view: () -> V) -> [String] {
        let w = width * zoom
        let content = Canvas(width: w, padded: padded) { view() }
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
        let padded: Bool
        @ViewBuilder let content: Content
        @Environment(\.theme) private var theme

        var body: some View {
            content
                .padding(padded ? theme.z(24) : 0)
                .frame(width: width, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
                .background(padded ? theme.background : theme.panel)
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
