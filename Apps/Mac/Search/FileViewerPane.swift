import SwiftUI
import AppKit
import EnsembleKit

/// A file's text, split into syntax-coloured lines, ready to show.
struct FileViewerContent: Sendable {
    enum Kind: Sendable, Equatable {
        case text
        /// Not text (an image, a binary): offered to other apps instead.
        case binary
        case unreadable(String)
    }

    var kind: Kind
    var lines: [AttributedString] = []
    /// Lines in the file, including ones past the display limit (of the part read: see `cutAtSize`).
    var totalLines = 0
    /// The file is larger than `maxBytes`: only its start was read, up to its last whole line.
    var cutAtSize = false

    static let maxBytes = 4 * 1024 * 1024
    static let maxLines = 20_000
    /// The highlighter leaves text over 40,000 characters plain, so a file is coloured in pieces below that.
    static let highlightPiece = 30_000
    /// How much of a file is coloured (about 3,000 lines of code, under half a second of work); the rest is plain.
    static let maxColored = 128 * 1024

    var isTruncated: Bool { cutAtSize || totalLines > lines.count }

    /// Reads and colours a file off the main thread.
    static func load(_ path: String, theme: Theme) async -> FileViewerContent {
        await Task.detached(priority: .userInitiated) { read(path, theme: theme) }.value
    }

    static func read(_ path: String, theme: Theme) -> FileViewerContent {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return FileViewerContent(kind: .unreadable("This file could not be opened."))
        }
        defer { try? handle.close() }
        // One byte past the limit says whether the file goes on.
        var data = (try? handle.read(upToCount: maxBytes + 1)) ?? Data()
        let cut = data.count > maxBytes
        if cut { data = data.prefix(maxBytes) }
        guard let decoded = decode(data, cut: cut) else { return FileViewerContent(kind: .binary) }
        let text = plainLineBreaks(decoded)
        let rawLines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let shown = rawLines.prefix(maxLines).joined(separator: "\n")
        let language = (path as NSString).pathExtension.lowercased()
        let highlighted = highlight(shown, language: language.isEmpty ? nil : language, theme: theme)
        return FileViewerContent(kind: .text, lines: split(highlighted), totalLines: rawLines.count, cutAtSize: cut)
    }

    /// Text already in memory (snapshots), coloured the same way.
    static func make(_ text: String, language: String?, theme: Theme) -> FileViewerContent {
        let text = plainLineBreaks(text)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return FileViewerContent(kind: .text, lines: split(highlight(text, language: language, theme: theme)), totalLines: lines.count)
    }

    /// The text of a file: UTF-32 or UTF-16 when it starts with a byte order mark, otherwise UTF-8, then Latin-1. Nil
    /// for a binary file (a NUL byte in the first 8 KB of a file without one). A read cut at `maxBytes` (`cut`) ends
    /// at its last line break first, so a character split by the cut cannot turn the whole file into Latin-1.
    static func decode(_ data: Data, cut: Bool) -> String? {
        let start = [UInt8](data.prefix(4))
        let wide: (encoding: String.Encoding, unit: Int)?
        if start.starts(with: [0xFF, 0xFE, 0, 0]) || start.starts(with: [0, 0, 0xFE, 0xFF]) {
            wide = (.utf32, 4)
        } else if start.starts(with: [0xFF, 0xFE]) || start.starts(with: [0xFE, 0xFF]) {
            wide = (.utf16, 2)
        } else {
            wide = nil
        }
        if let wide {
            var body = cut ? data.prefix(data.count - data.count % wide.unit) : data
            // A cut can still split a pair of UTF-16 units: drop a unit at a time.
            for _ in 0..<3 {
                if let text = String(data: body, encoding: wide.encoding) { return text }
                guard cut, body.count > wide.unit * 2 else { return nil }
                body = body.prefix(body.count - wide.unit)
            }
            return nil
        }
        if data.prefix(8192).contains(0) { return nil }
        var body = data
        if cut, let lastBreak = data.lastIndex(of: 10) { body = data[data.startIndex..<lastBreak] }
        if let text = String(data: body, encoding: .utf8) { return text }
        // A cut with no line break before it: drop the part of a character at the end.
        if cut {
            for drop in 1...3 where body.count > drop {
                if let text = String(data: body.prefix(body.count - drop), encoding: .utf8) { return text }
            }
        }
        return String(data: body, encoding: .isoLatin1)
    }

    /// Windows (CR LF) and old Mac (CR) line ends as plain line breaks. Swift reads CR LF as one character, not equal
    /// to "\n", so splitting at "\n" would leave such a file on one line, and a comment would colour the rest of it.
    static func plainLineBreaks(_ text: String) -> String {
        guard text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Colours the text in pieces of whole lines, each under the highlighter's limit, so a long file keeps its
    /// colours: its first `maxColored` bytes, and the rest in plain text (colouring megabytes takes many seconds). A
    /// block comment that crosses from one piece into the next is coloured as a comment in the first only.
    static func highlight(_ text: String, language: String?, theme: Theme) -> AttributedString {
        guard text.utf8.count > highlightPiece else { return SyntaxHighlighter.highlight(text, language: language, theme: theme) }
        var result = AttributedString()
        var piece: [Substring] = []
        var pieceSize = 0
        var colored = 0
        var first = true
        func append(_ part: AttributedString) {
            if !first {
                var lineBreak = AttributedString("\n")
                lineBreak.foregroundColor = theme.textPrimary
                result.append(lineBreak)
            }
            first = false
            result.append(part)
        }
        func flush() {
            guard !piece.isEmpty else { return }
            append(SyntaxHighlighter.highlight(piece.joined(separator: "\n"), language: language, theme: theme))
            colored += pieceSize
            piece = []
            pieceSize = 0
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            if pieceSize + line.utf8.count > highlightPiece {
                flush()
                if colored >= maxColored {
                    var rest = AttributedString(lines[index...].joined(separator: "\n"))
                    rest.foregroundColor = theme.textPrimary
                    append(rest)
                    return result
                }
            }
            piece.append(line)
            pieceSize += line.utf8.count + 1
        }
        flush()
        return result
    }

    /// The coloured text cut at line breaks, keeping each run's colour.
    static func split(_ text: AttributedString) -> [AttributedString] {
        var lines = [AttributedString()]
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let color = run.foregroundColor
            for (index, part) in piece.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { lines.append(AttributedString()) }
                guard !part.isEmpty else { continue }
                var segment = AttributedString(String(part).replacingOccurrences(of: "\t", with: "    "))
                segment.foregroundColor = color
                lines[lines.count - 1].append(segment)
            }
        }
        return lines
    }
}

/// Counts files opened in the viewer (`SearchCenter.openFile`). A viewer that already shows the file reads it again
/// (an agent may have changed it since), and a narrow Files pane turns from its tree to the file.
@Observable @MainActor
final class FileViewerOpens {
    static let shared = FileViewerOpens()
    private(set) var count = 0

    func opened() { count &+= 1 }
}

/// The file viewer on the right of the window: line numbers, syntax colours, scrolled to the line an agent
/// mentioned, with Attach to message, Copy path, Reveal in Finder and Open in.
struct FileViewerPane: View {
    let link: FileLink
    /// The session's folder, for showing the path relative to it.
    let base: String
    let onClose: () -> Void
    /// Space left for the title bar (the panel toggle sits there).
    var topInset: CGFloat = 46
    /// Attaches the file at this path to the message box of the pane's session. Nil where no message box can take
    /// it, and then the button is not shown.
    var onAttach: ((String) -> Void)?
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var content: FileViewerContent?
    @State private var copied = false
    @State private var attached = false

    static let width: CGFloat = 520

    /// Snapshots pass the content in, since they cannot wait for the load.
    init(link: FileLink, base: String, onClose: @escaping () -> Void, topInset: CGFloat = 46, content: FileViewerContent? = nil,
         onAttach: ((String) -> Void)? = nil) {
        self.link = link
        self.base = base
        self.onClose = onClose
        self.topInset = topInset
        self.onAttach = onAttach
        self._content = State(initialValue: content)
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: topInset)
            header
            HLine()
            bodyView
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.panel)
        .task(id: loadKey) {
            guard !isSnapshot else { return }
            content = await FileViewerContent.load(link.path, theme: theme)
        }
    }

    /// What the loaded lines depend on: the file, each time a file is opened (the same file opened again is read
    /// again), and the colours baked into the lines (a new palette, or light and dark, colours them again).
    private struct LoadKey: Equatable {
        var path: String
        var opens: Int
        var colors: [Color]
    }

    private var loadKey: LoadKey {
        LoadKey(path: link.path, opens: FileViewerOpens.shared.count,
                colors: [theme.textPrimary, theme.syntaxKeyword, theme.syntaxString, theme.syntaxComment,
                         theme.syntaxNumber, theme.syntaxType])
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: theme.z(8)) {
            Image(systemName: "doc.text")
                .font(theme.font(size: 13))
                .foregroundStyle(theme.textTertiary)
            VStack(alignment: .leading, spacing: theme.z(1)) {
                Text(link.fileName)
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(folderText)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .help(link.path)
            Spacer(minLength: theme.z(6))
            if let onAttach, canAttach {
                IconButton(attached ? "checkmark" : "paperclip", help: attached ? "Attached" : "Attach to message", size: 26) {
                    // A file removed since it was read is not attached: say so, and the button goes.
                    guard FileManager.default.fileExists(atPath: link.path) else {
                        content = FileViewerContent(kind: .unreadable("This file no longer exists."))
                        return
                    }
                    onAttach(link.path)
                    attached = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        attached = false
                    }
                }
            }
            IconButton(copied ? "checkmark" : "doc.on.doc", help: copied ? "Copied" : "Copy path", size: 26) {
                FileActions.copyPath(link)
                copied = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            IconButton("folder", help: "Reveal in Finder", size: 26) { FileActions.reveal(link) }
            OpenInMenu(link: link)
            IconButton("xmark", help: "Close the file viewer", size: 26, action: onClose)
        }
        .padding(.leading, theme.z(14))
        .padding(.trailing, theme.z(8))
        .frame(height: theme.z(46))
    }

    /// A file that could not be opened (it is gone, or may not be read) has nothing to attach.
    private var canAttach: Bool {
        if case .unreadable = content?.kind { return false }
        return true
    }

    /// "Sources/App" relative to the session folder, or the abbreviated folder when outside it.
    private var folderText: String {
        let folder = (link.path as NSString).deletingLastPathComponent
        let relative = Format.relativePath(folder, base: base)
        let shown = folder == base ? Format.folderName(base) : relative
        return link.line.map { "\(shown), line \($0)" } ?? shown
    }

    // MARK: Body

    @ViewBuilder private var bodyView: some View {
        switch content?.kind {
        case nil:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .binary:
            message("This file is not text", detail: "Open it in another app with Open in.")
        case .unreadable(let reason):
            message("Could not show this file", detail: reason)
        case .text:
            if let content { CodeLines(content: content, targetLine: link.line) }
        }
    }

    private func message(_ title: String, detail: String) -> some View {
        VStack(spacing: theme.z(6)) {
            Text(title)
                .font(theme.font(size: 13.5, weight: .medium))
                .foregroundStyle(theme.textSecondary)
            Text(detail)
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The "Open in" menu: the installed editors, in the app's own menu popover.
private struct OpenInMenu: View {
    let link: FileLink
    @Environment(\.theme) private var theme
    @State private var open = false

    var body: some View {
        let editors = ExternalEditors.installed
        Button { open.toggle() } label: { label }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(editors.isEmpty)
            .help(editors.isEmpty ? "No supported editor is installed"
                  : link.line.map { "Open in another app at line \($0)" } ?? "Open in another app")
            .accessibilityLabel("Open in")
            .appMenu(isPresented: $open, width: 220) {
                [AppMenuSection(id: "editors", items: editors.map { editor in
                    AppMenuItem(id: editor.id, title: editor.name, symbol: "arrow.up.forward.app") { ExternalEditors.open(link, in: editor) }
                })]
            }
    }

    private var label: some View {
        HStack(spacing: theme.z(4)) {
            Text("Open in")
            Image(systemName: "chevron.down").font(theme.font(size: 8.5, weight: .semibold))
        }
        .font(theme.font(size: 12, weight: .medium))
        .foregroundStyle(theme.textSecondary)
        .padding(.horizontal, theme.z(9))
        .frame(height: theme.z(24))
        .background(RoundedRectangle(cornerRadius: theme.z(6), style: .continuous).strokeBorder(theme.border))
        .contentShape(Rectangle())
    }
}

/// Numbered, coloured lines; the target line is marked and scrolled to.
private struct CodeLines: View {
    let content: FileViewerContent
    let targetLine: Int?
    @Environment(\.theme) private var theme
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        let digits = max(3, String(content.lines.count).count)
        let numberWidth = theme.z(CGFloat(digits) * 7.6 + 14)
        if isSnapshot {
            // No scrolling in snapshots: start a few lines above the target.
            let start = max(0, (targetLine ?? 1) - 8)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(start..<min(content.lines.count, start + 60), id: \.self) { index in
                    line(index, numberWidth: numberWidth)
                }
            }
            .padding(.vertical, theme.z(8))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(content.lines.indices, id: \.self) { index in
                            line(index, numberWidth: numberWidth).id(index + 1)
                        }
                        if content.isTruncated {
                            Text(content.cutAtSize
                                 ? "Showing the first \(content.lines.count.formatted()) lines. The file is larger than \(FileViewerContent.maxBytes / 1024 / 1024) MB."
                                 : "Showing the first \(content.lines.count.formatted()) of \(content.totalLines.formatted()) lines")
                                .font(theme.font(size: 11.5))
                                .foregroundStyle(theme.textTertiary)
                                .padding(.leading, numberWidth + theme.z(12))
                                .padding(.vertical, theme.z(10))
                        }
                    }
                    .padding(.vertical, theme.z(8))
                }
                // Again when the file was read again (it may have grown past the line).
                .task(id: [targetLine ?? 0, content.lines.count]) {
                    guard let targetLine else { return }
                    try? await Task.sleep(for: .milliseconds(60))
                    proxy.scrollTo(min(targetLine, content.lines.count), anchor: .center)
                }
            }
        }
    }

    private func line(_ index: Int, numberWidth: CGFloat) -> some View {
        let number = index + 1
        let isTarget = number == targetLine
        return HStack(alignment: .firstTextBaseline, spacing: theme.z(12)) {
            Text("\(number)")
                .font(theme.font(size: 11.5, design: .monospaced))
                .foregroundStyle(isTarget ? theme.textPrimary : theme.textTertiary)
                .frame(width: numberWidth, alignment: .trailing)
            Text(content.lines[index])
                .font(theme.font(size: 12, design: .monospaced))
                .lineSpacing(theme.z(2))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .selectableText()
        }
        .padding(.trailing, theme.z(12))
        .padding(.vertical, theme.z(1.5))
        .background(isTarget ? theme.accent.opacity(0.14) : .clear)
        .overlay(alignment: .leading) {
            if isTarget { Rectangle().fill(theme.accent).frame(width: theme.z(2)) }
        }
    }
}
