import SwiftUI
import EnsembleKit

/// Settings > Models > Folder defaults: every folder that has its own default model (`FolderRules`), with Remove. A
/// folder's default is set on the new session page ("Always use ... in this folder"). For a settings `Form`.
struct FolderDefaultsSection: View {
    let store: SessionStore
    @Environment(\.theme) private var theme

    var body: some View {
        let rules = store.folderRules
        let entries = rules.all.filter { $0.rule.defaultModel != nil }
        Section {
            if entries.isEmpty {
                Text("No folder has its own default model")
                    .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(entries) { entry in
                    FolderDefaultRow(entry: entry, modelName: entry.rule.defaultModel.map { store.modelName($0) } ?? "",
                                     usable: entry.rule.defaultModel.map { store.isFolderDefaultUsable($0) } ?? true) {
                        rules.remove(entry.folder)
                    }
                }
            }
            if let problem = rules.saveError ?? rules.loadError {
                Text(problem)
                    .font(theme.font(size: 12))
                    .foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Folder defaults")
        } footer: {
            Text("New sessions and new scheduled tasks in one of these folders, or in a folder inside it, start on its model instead of the default model. To add a folder, choose the folder and the model on the new session page and tick the box beside the model.")
                .font(theme.font(size: 11.5))
                .foregroundStyle(theme.textTertiary)
        }
    }
}

/// One folder and its model. A model that cannot run now says so, because new sessions there use the default model.
private struct FolderDefaultRow: View {
    let entry: FolderRuleEntry
    let modelName: String
    let usable: Bool
    let onRemove: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.z(10)) {
            Image(systemName: "folder")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textSecondary)
                .frame(width: theme.z(16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: theme.z(1)) {
                Text(Format.folderName(entry.folder))
                    .lineLimit(1)
                Text(Format.abbreviatedPath(entry.folder))
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .help(entry.folder)
            Spacer(minLength: theme.z(12))
            VStack(alignment: .trailing, spacing: theme.z(1)) {
                Text(modelName)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                if !usable {
                    Text("Cannot run now. The default model is used")
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.warning)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Button("Remove", action: onRemove)
                .help("New sessions in \(Format.folderName(entry.folder)) start on the default model again")
                .accessibilityLabel("Remove the default model of \(Format.folderName(entry.folder))")
        }
        .accessibilityElement(children: .contain)
    }
}
