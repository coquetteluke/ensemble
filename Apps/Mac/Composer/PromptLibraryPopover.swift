import SwiftUI
import EnsembleKit

/// Popover for searching, inserting, creating and managing reusable prompt templates (Shift-Command-L).
struct PromptLibraryPopover: View {
    let currentDraft: String
    let onInsert: (String) -> Void
    let onClose: () -> Void

    @Environment(\.theme) private var theme
    @State private var query = ""
    @State private var selectedCategory: String? = nil
    @State private var creating = false
    @State private var newTitle = ""
    @State private var newCategory = "Custom"
    @State private var newBody = ""

    private let library = PromptLibraryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: theme.z(8)) {
                Image(systemName: "text.book.closed")
                    .font(theme.font(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.accent)
                Text("Prompt library")
                    .font(theme.font(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 0)
                if !creating {
                    Button {
                        newTitle = ""
                        newCategory = "Custom"
                        newBody = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        creating = true
                    } label: {
                        Label("New", systemImage: "plus")
                            .font(theme.font(size: 11.5, weight: .medium))
                            .foregroundStyle(theme.accent)
                    }
                    .buttonStyle(.plain)
                    .help(currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Create a saved prompt" : "Save current draft as a prompt")
                }
            }
            .padding(.horizontal, theme.z(14))
            .padding(.top, theme.z(12))
            .padding(.bottom, theme.z(8))

            if creating {
                createForm
            } else {
                browseList
            }
        }
        .frame(width: theme.z(360))
        .background(theme.popover)
    }

    private var browseList: some View {
        let items = library.search(query, category: selectedCategory)
        return VStack(alignment: .leading, spacing: 0) {
            InputField("Search prompts", text: $query, icon: "magnifyingglass", height: 28)
                .padding(.horizontal, theme.z(12))
                .padding(.bottom, theme.z(8))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: theme.z(5)) {
                    categoryPill(nil, label: "All")
                    ForEach(library.categories, id: \.self) { category in
                        categoryPill(category, label: category)
                    }
                }
                .padding(.horizontal, theme.z(12))
            }
            .padding(.bottom, theme.z(8))

            HLine()

            if items.isEmpty {
                Text("No prompts match")
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: theme.z(110))
            } else {
                ScrollView {
                    VStack(spacing: theme.z(3)) {
                        ForEach(items) { prompt in
                            PromptRowView(prompt: prompt, onInsert: {
                                onInsert(prompt.body)
                                onClose()
                            }, onDelete: prompt.isBuiltIn ? nil : {
                                library.delete(prompt.id)
                            })
                        }
                    }
                    .padding(theme.z(6))
                }
                .frame(maxHeight: theme.z(310))
            }
        }
    }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: theme.z(10)) {
            HLine()
            VStack(alignment: .leading, spacing: theme.z(8)) {
                InputField("Title (e.g. Check Swift concurrency)", text: $newTitle, height: 28)
                InputField("Category (e.g. Review, Testing)", text: $newCategory, height: 26)
                TextEditor(text: $newBody)
                    .font(theme.font(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .padding(theme.z(6))
                    .frame(height: theme.z(110))
                    .background(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).fill(theme.codeBackground))
                    .overlay(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).strokeBorder(theme.border))
                HStack(spacing: theme.z(8)) {
                    Button("Save prompt") {
                        if library.add(title: newTitle, category: newCategory, body: newBody) != nil {
                            creating = false
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || newBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") { creating = false }
                        .buttonStyle(SecondaryButtonStyle())
                    Spacer(minLength: 0)
                }
            }
            .padding(theme.z(12))
        }
    }

    private func categoryPill(_ value: String?, label: String) -> some View {
        let active = selectedCategory == value
        return Button {
            selectedCategory = value
        } label: {
            Text(label)
                .font(theme.font(size: 11.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
                .padding(.horizontal, theme.z(9))
                .frame(height: theme.z(22))
                .background(Capsule().fill(active ? theme.selection : .clear))
                .overlay(Capsule().strokeBorder(active ? theme.border : theme.border.opacity(0.5)))
        }
        .buttonStyle(.plain)
    }
}

private struct PromptRowView: View {
    let prompt: SavedPrompt
    let onInsert: () -> Void
    let onDelete: (() -> Void)?
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: theme.z(8)) {
            Button(action: onInsert) {
                VStack(alignment: .leading, spacing: theme.z(3)) {
                    HStack(spacing: theme.z(6)) {
                        Text(prompt.title)
                            .font(theme.font(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        Text(prompt.category)
                            .font(theme.font(size: 10.5, weight: .medium))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, theme.z(6))
                            .frame(height: theme.z(16))
                            .background(Capsule().fill(theme.accent.opacity(0.12)))
                        Spacer(minLength: 0)
                    }
                    Text(prompt.body)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if hovering, let onDelete {
                IconButton("trash", help: "Delete prompt", size: 22, action: onDelete)
            }
        }
        .padding(.horizontal, theme.z(10))
        .padding(.vertical, theme.z(8))
        .background(RoundedRectangle(cornerRadius: theme.z(8), style: .continuous).fill(hovering ? theme.hover : .clear))
        .onHover { hovering = $0 }
    }
}
