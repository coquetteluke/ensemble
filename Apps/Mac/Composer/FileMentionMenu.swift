import SwiftUI
import EnsembleKit

/// The `@` menu above the composer: files of the session's folder that match what is typed after the `@`, in the
/// look of the `/` menu. Arrow keys move, Return or Tab picks, Esc closes (handled by the composer).
struct FileMentionMenu: View {
    let files: [FileTreeEntry]
    /// The session's folder. Each row shows its file's folder below it.
    let root: String
    let selection: Int
    /// The search for what is typed now has not answered yet, and nothing found before matches it.
    var searching = false
    let onHover: (Int) -> Void
    let onPick: (FileTreeEntry) -> Void
    @Environment(\.theme) private var theme

    /// Rows on screen before the list scrolls.
    static let visibleRows = 8

    var body: some View {
        ScrollViewReader { proxy in
            AdaptiveScroll(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Files")
                        .font(theme.font(size: 11, weight: .semibold))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.horizontal, theme.z(12))
                        .frame(height: theme.z(14))
                        .padding(.top, theme.z(8))
                        .padding(.bottom, theme.z(4))
                    if files.isEmpty, searching {
                        searchingRow
                    }
                    ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                        row(file, selected: index == selection)
                            .id(file.id)
                            .onHover { if $0 { onHover(index) } }
                            .onTapGesture { onPick(file) }
                            .help(file.path)
                    }
                }
                .padding(.bottom, theme.z(6))
            }
            // The 26 pt title, eight 30 pt rows and the bottom padding, so the list never ends through the middle of a row.
            .frame(maxHeight: theme.z(26 + CGFloat(Self.visibleRows) * 30 + 6))
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
            .onChange(of: selection) {
                if files.indices.contains(selection) { proxy.scrollTo(files[selection].id) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).fill(theme.popover))
        .overlay(RoundedRectangle(cornerRadius: theme.z(12), style: .continuous).strokeBorder(theme.border))
        .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: theme.z(14), y: theme.z(4))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files")
    }

    private func row(_ file: FileTreeEntry, selected: Bool) -> some View {
        let folder = FileTree.folder(of: file.path, under: root)
        return HStack(spacing: theme.z(10)) {
            Image(systemName: file.symbolName())
                .font(theme.font(size: 12))
                .foregroundStyle(selected ? theme.textPrimary : theme.textSecondary)
                .frame(width: theme.z(18))
            Text(file.name)
                .font(theme.font(size: 13, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            if !folder.isEmpty {
                Text(folder)
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(12))
        .frame(height: theme.z(30))
        .background(
            RoundedRectangle(cornerRadius: theme.z(7), style: .continuous)
                .fill(selected ? theme.raisedSelection : .clear)
                .padding(.horizontal, theme.z(4))
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folder.isEmpty ? file.name : "\(file.name), in \(folder)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var searchingRow: some View {
        HStack(spacing: theme.z(10)) {
            Spinner(size: 10)
                .frame(width: theme.z(18))
            Text("Searching files")
                .font(theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, theme.z(12))
        .frame(height: theme.z(30))
    }
}
