import SwiftUI
import QuickLook

// The card a `generate_image` call leaves in its session (`GeneratedImage`): asking first where the mode asks, then the
// picture while it is made, the picture itself, or why there is none. Drawn under the transcript item that was newest
// when the call arrived (`TranscriptList`). Every action goes through `TranscriptActions`, so the card is the same on
// any platform; the Mac app fills Reveal in Finder and Copy.

extension GeneratedImage {
    /// The card's title line.
    public var cardTitle: String {
        let model = modelName.isEmpty ? "the image model" : modelName
        switch status {
        case .waitingForApproval: return "Make this picture with \(model)?"
        case .generating: return "Making a picture with \(model)"
        case .saved: return "Picture by \(model)"
        case .failed: return "No picture was made"
        case .denied: return "Picture rejected"
        case .needsModel: return modelName.isEmpty ? "No image model is set" : "\(modelName) is not available"
        }
    }

    /// "$0.04", "Free" or nil when the provider did not say.
    public var costLabel: String? {
        if let costUSD, costUSD > 0 { return Format.usd(costUSD) }
        if costUSD == 0 || billing == .free { return status == .saved ? "Free" : nil }
        return nil
    }

    /// "PNG, 1.3 MB" once saved.
    public var fileLabel: String? {
        guard let format else { return nil }
        guard let byteCount else { return format }
        return "\(format), \(GeneratedImageFiles.sizeText(byteCount))"
    }
}

public struct GeneratedImageCardView: View {
    let image: GeneratedImage
    @Environment(\.theme) private var theme
    @Environment(\.transcriptActions) private var actions
    @State private var preview: URL?
    @State private var choosingModel = false
    @State private var dismissHovered = false

    public init(image: GeneratedImage) {
        self.image = image
    }

    public var body: some View {
        if image.status == .denied {
            deniedRow
        } else {
            card
        }
    }

    private var asks: Bool { image.status == .waitingForApproval }

    private var card: some View {
        VStack(alignment: .leading, spacing: theme.z(10)) {
            header
            switch image.status {
            case .waitingForApproval:
                promptBox(lines: 8)
                approvalFacts
                approvalButtons
            case .generating:
                promptText(lines: 2)
            case .saved:
                savedBody
            case .failed(let reason):
                promptText(lines: 2)
                problemLine(reason)
                failureButtons
            case .needsModel:
                promptText(lines: 2)
                Text(image.modelName.isEmpty
                     ? "Choose the model that makes pictures for every session. Ensemble's image tool uses it whatever model the session runs on."
                     : "\(image.modelName) was chosen to make pictures, and it is no longer offered. Choose another.")
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                failureButtons
            case .denied:
                EmptyView()
            }
        }
        .padding(theme.z(asks ? 14 : 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.z(10), style: .continuous).fill(theme.elevated))
        .overlay(
            RoundedRectangle(cornerRadius: theme.z(10), style: .continuous)
                .strokeBorder(asks ? theme.warning.opacity(0.45) : theme.border, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(image.cardTitle). \(image.prompt)")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: theme.z(8)) {
            Group {
                if image.status == .generating {
                    Spinner(size: 11, color: theme.accent)
                } else {
                    Image(systemName: headerSymbol)
                        .font(theme.font(size: 12, weight: .medium))
                        .foregroundStyle(headerTint)
                }
            }
            .frame(width: theme.z(14))
            Text(image.cardTitle)
                .font(theme.font(size: 13, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: theme.z(8))
            if let cost = image.costLabel {
                Text(cost)
                    .font(theme.font(size: 11.5).monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, theme.z(6))
                    .padding(.vertical, theme.z(2))
                    .background(Capsule().fill(theme.codeBackground))
                    .help("What \(image.providerName.isEmpty ? "the provider" : image.providerName) charged for this picture")
            }
            Text(image.created.formatted(date: .omitted, time: .shortened))
                .font(theme.font(size: 11))
                .foregroundStyle(theme.textTertiary)
                .fixedSize()
            if image.status.isSettled {
                dismissButton
            }
        }
    }

    private var headerSymbol: String {
        switch image.status {
        case .waitingForApproval: "photo.badge.plus"
        case .saved: "photo"
        case .failed: "exclamationmark.triangle"
        case .needsModel: "photo.badge.exclamationmark"
        case .generating, .denied: "photo"
        }
    }

    private var headerTint: Color {
        switch image.status {
        case .waitingForApproval, .needsModel: theme.warning
        case .failed: theme.danger
        default: theme.accent
        }
    }

    private var dismissButton: some View {
        Button { actions.dismissImage(image.id) } label: {
            Image(systemName: "xmark")
                .font(theme.font(size: 10, weight: .semibold))
                .foregroundStyle(dismissHovered ? theme.textPrimary : theme.textTertiary)
                .frame(width: theme.z(20), height: theme.z(20))
                .background(
                    RoundedRectangle(cornerRadius: theme.z(5), style: .continuous)
                        .fill(dismissHovered ? theme.raisedHover : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { dismissHovered = $0 }
        .help(image.path == nil ? "Remove this card" : "Remove this card. The picture's file stays.")
        .accessibilityLabel("Remove this card")
    }

    // MARK: Prompt

    private func promptText(lines: Int) -> some View {
        Text(image.prompt)
            .font(theme.font(size: 12.5))
            .foregroundStyle(theme.textSecondary)
            .lineLimit(lines)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .help(image.prompt)
    }

    /// The whole prompt as it is sent, in the permission card's command box.
    private func promptBox(lines: Int) -> some View {
        Text(image.prompt)
            .font(theme.font(size: 12.5))
            .foregroundStyle(theme.textPrimary)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, theme.z(10))
            .padding(.vertical, theme.z(8))
            .background(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).fill(theme.codeBackground))
            .overlay(RoundedRectangle(cornerRadius: theme.z(7), style: .continuous).strokeBorder(theme.separator))
            .selectableText()
            .help(image.prompt)
    }

    // MARK: Asking

    private var approvalFacts: some View {
        VStack(alignment: .leading, spacing: theme.z(4)) {
            fact("Sent to", image.providerName.isEmpty ? image.modelName : "\(image.providerName), \(image.modelName)")
            if !image.priceNote.isEmpty { fact("Cost", image.priceNote) }
            if let destination = image.destination { fact("Saved to", Format.abbreviatedPath(destination), monospaced: true) }
            if let note = image.alwaysNote {
                Text(note)
                    .font(theme.font(size: 11.5))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, theme.z(2))
            }
        }
    }

    private func fact(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.z(8)) {
            Text(label)
                .font(theme.font(size: 12))
                .foregroundStyle(theme.textTertiary)
                .frame(width: theme.z(64), alignment: .leading)
            Text(value)
                .font(monospaced ? theme.font(size: 11.5, design: .monospaced) : theme.font(size: 12.5))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var approvalButtons: some View {
        FlowRow(spacing: theme.z(8)) {
            Button("Allow once") { actions.answerImage(image.id, .once) }
                .buttonStyle(PrimaryButtonStyle())
                .help("Make this picture")
            if image.allowsAlways {
                Button("Always for this session") { actions.answerImage(image.id, .always) }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Make this picture and the next ones in this session without asking")
            }
            Button("Reject") { actions.answerImage(image.id, .deny) }
                .buttonStyle(SecondaryButtonStyle(foreground: theme.danger))
                .help("Do not make this picture. The agent is told.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, theme.z(2))
    }

    // MARK: Saved

    @ViewBuilder private var savedBody: some View {
        if let path = image.path {
            Button {
                preview = URL(fileURLWithPath: path)
            } label: {
                PictureThumbnail(path: path, label: (path as NSString).lastPathComponent, height: 180)
            }
            .buttonStyle(.plain)
            .help("Open the picture in Quick Look")
            .accessibilityLabel("Picture, open in Quick Look")
            .quickLookPreview($preview)
        }
        promptText(lines: 2)
        HStack(spacing: theme.z(8)) {
            if let path = image.path {
                Text(Format.abbreviatedPath(path))
                    .font(theme.font(size: 11.5, design: .monospaced))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
                if let label = image.fileLabel {
                    Text(label)
                        .font(theme.font(size: 11.5))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            Spacer(minLength: 0)
        }
        if let path = image.path {
            HStack(spacing: theme.z(8)) {
                Button("Reveal in Finder") { actions.revealFile(path) }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Show the picture's file in Finder")
                Button("Copy") { actions.copyPicture(path) }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Copy the picture")
                    .accessibilityLabel("Copy the picture")
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: No picture

    private func problemLine(_ reason: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.z(6)) {
            Image(systemName: "exclamationmark.triangle")
                .font(theme.font(size: 11))
            Text(reason)
                .font(theme.font(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
                .selectableText()
        }
        .foregroundStyle(theme.danger)
    }

    @ViewBuilder private var failureButtons: some View {
        let offersModel = image.status == .needsModel || image.needsAnotherModel
        if offersModel || image.canRetry {
            HStack(spacing: theme.z(8)) {
                if image.status == .needsModel {
                    chooseModelButton(PrimaryButtonStyle())
                } else if offersModel {
                    chooseModelButton(SecondaryButtonStyle())
                }
                if image.canRetry {
                    Button("Try again") { actions.retryImage(image.id) }
                        .buttonStyle(SecondaryButtonStyle())
                        .help("Send the same request to \(image.modelName) once more")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func chooseModelButton<S: ButtonStyle>(_ style: S) -> some View {
        Button("Choose a model") { choosingModel.toggle() }
            .buttonStyle(style)
            .help("Choose the model that makes pictures, then make this one")
            .popover(isPresented: $choosingModel, arrowEdge: .bottom) {
                ImageModelChoiceList(models: actions.imageModels, current: image.model) { ref in
                    choosingModel = false
                    actions.chooseImageModel(image.id, ref)
                } onOpenSettings: {
                    choosingModel = false
                    actions.openImageSettings()
                }
                .ensembleTheme()
            }
            // The agent may still be working: Escape closes the list and leaves the agent alone.
            .escapeClosesPopover($choosingModel)
    }

    /// A rejected or unanswered request: one line, like an answered permission.
    private var deniedRow: some View {
        HStack(spacing: theme.z(8)) {
            Image(systemName: "xmark.circle")
                .font(theme.font(size: 12))
                .foregroundStyle(theme.danger)
                .frame(width: theme.z(16))
            Text("\(Text("Picture rejected").foregroundStyle(theme.textSecondary)) \(Text(image.prompt).foregroundStyle(theme.textPrimary))")
                .font(theme.font(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(image.prompt)
            Spacer(minLength: theme.z(8))
            dismissButton
        }
        .frame(minHeight: theme.z(22))
        .accessibilityElement(children: .combine)
    }
}

/// The models a card without one can choose from: one row per image model, a check on the current one. Choosing sets
/// the image model for every session (Settings, Models, Task routing) and makes the card's picture.
struct ImageModelChoiceList: View {
    let models: [ImageModel]
    let current: ModelRef?
    let onPick: (ModelRef) -> Void
    let onOpenSettings: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.z(2)) {
            Text("Make pictures with")
                .font(theme.font(size: 11, weight: .semibold))
                .foregroundStyle(theme.textTertiary)
                .padding(.horizontal, theme.z(10))
                .padding(.top, theme.z(4))
                .padding(.bottom, theme.z(2))
            let usable = models.filter(\.available)
            if usable.isEmpty {
                Text("No model that makes pictures is set up. Add a key for a provider with image models under Accounts.")
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.z(10))
                    .padding(.vertical, theme.z(4))
            }
            ForEach(usable) { model in
                Button { onPick(model.ref) } label: {
                    HStack(alignment: .top, spacing: theme.z(10)) {
                        VStack(alignment: .leading, spacing: theme.z(2)) {
                            Text(model.name)
                                .font(theme.font(size: 13, weight: .medium))
                                .foregroundStyle(theme.textPrimary)
                            Text("\(model.providerName), \(Self.price(model.billing))")
                                .font(theme.font(size: 11.5))
                                .foregroundStyle(theme.textTertiary)
                        }
                        Spacer(minLength: theme.z(8))
                        if model.ref.isSameModel(as: current) {
                            Image(systemName: "checkmark")
                                .font(theme.font(size: 11, weight: .semibold))
                                .foregroundStyle(theme.accent)
                                .frame(height: theme.z(18))
                        }
                    }
                    .padding(.horizontal, theme.z(10))
                    .padding(.vertical, theme.z(7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7), raised: true))
            }
            HLine(color: theme.border)
                .padding(.vertical, theme.z(4))
                .padding(.horizontal, theme.z(6))
            Button(action: onOpenSettings) {
                Text("Open task routing in Settings")
                    .font(theme.font(size: 12.5))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, theme.z(10))
                    .padding(.vertical, theme.z(6))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle(selected: false, cornerRadius: theme.z(7), raised: true))
        }
        .padding(theme.z(6))
        .frame(width: theme.z(300))
        .background(theme.popover)
    }

    /// Who pays, in a few words.
    static func price(_ billing: ModelBilling) -> String {
        switch billing {
        case .free: "free"
        case .local: "on this Mac"
        case .subscription: "included in your plan"
        case .apiKey: "billed to your key"
        }
    }
}
