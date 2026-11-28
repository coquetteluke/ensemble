import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import EnsembleKit

/// Snapshots of the setup screen (each step) and of the file drop overlay over the new session page, dark and light.
/// Called from `SnapshotRenderer.run`.
@MainActor
enum SetupSnapshots {
    @discardableResult
    static func render(to directory: URL, zoom: CGFloat) -> [String] {
        var written: [String] = []
        let suffix = zoom == 1 ? "" : "-\(Int((zoom * 100).rounded()))"
        let store = SessionStore(engine: PreviewEngine())
        store.seed(PreviewData.seed())
        let window = WindowState()
        for scheme in [ColorScheme.dark, .light] {
            let tone = scheme == .dark ? "dark" : "light"
            for step in SetupView.Step.allCases where step != .accounts {
                written += save("setup-\(step.rawValue)-\(step)-\(tone)\(suffix)", to: directory, size: CGSize(width: 1100, height: 760),
                                zoom: zoom, scheme: scheme) {
                    SetupView(store: store, window: window, onFinish: {}, initialStep: step)
                }
            }
            written += save("setup-drop-overlay-\(tone)\(suffix)", to: directory, size: CGSize(width: 900, height: 620),
                            zoom: zoom, scheme: scheme) {
                ZStack {
                    NewSessionPage(store: store, window: window, initialDirectory: "/Users/sam/Projects/widgets")
                    FileDropOverlayView()
                }
            }
        }
        print("Rendered \(written.count) setup snapshots:")
        for path in written { print(path) }
        return written
    }

    private static func save<V: View>(_ name: String, to directory: URL, size: CGSize, zoom: CGFloat, scheme: ColorScheme,
                                      @ViewBuilder _ view: () -> V) -> [String] {
        let content = view()
            .frame(width: size.width * zoom, height: size.height * zoom)
            .ensembleTheme()
            .environment(\.colorScheme, scheme)
            .environment(\.isSnapshot, true)
            .environment(\.zoom, zoom)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage else {
            print("Failed to render \(name)")
            return []
        }
        let url = directory.appendingPathComponent(name + ".png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return [] }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? [url.path] : []
    }
}
