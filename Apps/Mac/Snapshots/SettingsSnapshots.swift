import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of the Settings page at 1100 x 760: every section, dark and light, at the requested zoom, plus General
/// at full height. Drawn in an offscreen window so scroll views and text fields render. The selected section is kept
/// in a separate defaults suite, so the app's own saved section is left alone. Called from `SnapshotRenderer.run`.
@MainActor
enum SettingsSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat) -> [String] {
        var written: [String] = []
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"
        let store = SessionStore(engine: PreviewEngine())
        store.seed(PreviewData.seed())
        let defaults = UserDefaults(suiteName: "ensemble-settings-snapshots") ?? .standard
        // The app always has a remote controller once the engine runs. Without one the Remote row is hidden and its
        // page is a title over nothing, which is what these snapshots showed until 2026-11-27.
        let remote = RemoteControlController.snapshot(relayStatus: .connected)
        // Local models shows the sample servers (Ollama running, LM Studio stopped) and their models in the engine's
        // list, on a fixed 16 GB, as the local-models- snapshots do. Its own store, so the other pages stay as they were.
        var localSeed = PreviewData.seed()
        localSeed.models += LocalModelSamples.engineModels
        let localStore = SessionStore(engine: PreviewEngine(seed: localSeed))
        localStore.seed(localSeed)
        localStore.watchLocalModels(LocalModelSamples.center())

        for section in SettingsSection.allCases {
            for scheme in [ColorScheme.dark, .light] {
                let tone = scheme == .dark ? "dark" : "light"
                defaults.set(section.rawValue, forKey: CustomizationsFocus.tabKey)
                let customizations = CustomizationsModel(fixed: CustomizationsSnapshots.sample(trusted: true), section: .rules,
                                                         home: CustomizationsSnapshots.home)
                let isLocal = section == .localModels
                let page = SettingsPage(store: isLocal ? localStore : store, remote: remote, onClose: {},
                                        customizationsModel: customizations,
                                        localModelsMemory: isLocal ? LocalModelsSnapshots.sixteenGB : nil)
                    .defaultAppStorage(defaults)
                let url = directory.appendingPathComponent("settings-page-\(section.rawValue)-\(tone)\(suffix).png")
                if let path = capture(page, size: CGSize(width: 1100, height: 760), zoom: zoom, scheme: scheme, to: url) {
                    written.append(path)
                }
            }
        }
        defaults.set(SettingsSection.general.rawValue, forKey: CustomizationsFocus.tabKey)
        let tall = SettingsPage(store: store, remote: remote, onClose: {}).defaultAppStorage(defaults)
        if let path = capture(tall, size: CGSize(width: 1100, height: 1500), zoom: zoom, scheme: .dark,
                              to: directory.appendingPathComponent("settings-page-general-full-dark\(suffix).png")) {
            written.append(path)
        }
        // The GitHub page drew the sample account and never ran gh, so no real account name reaches a snapshot.
        print("Settings GitHub check: gh never ran \(GitHubSettingsSection.checksRun == 0)")
        print("Rendered \(written.count) settings snapshots:")
        for path in written { print(path) }
        return written
    }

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

/// One settings section drawn the way the Settings page draws it (Ensemble's form style and the page's inset), for
/// snapshots of a section on its own.
struct SettingsSectionSnapshot<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        Form { content }
            .settingsControls()
            .zoomedForm()
            .padding(.horizontal, theme.z(SettingsPage.contentInset))
            .padding(.vertical, theme.z(24))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(theme.background)
    }
}
