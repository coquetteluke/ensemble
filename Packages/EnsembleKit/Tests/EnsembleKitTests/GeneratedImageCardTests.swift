import Foundation
import Testing
@testable import EnsembleKit

/// What a picture card says in each state, and where cards that are not transcript items are placed.
@Suite struct GeneratedImageCardTests {
    static let model = ModelRef(providerID: "openai", id: "gpt-image-2")

    static func card(_ status: GeneratedImage.Status, name: String = "GPT Image 2", billing: ModelBilling? = .apiKey,
                     cost: Double? = nil) -> GeneratedImage {
        GeneratedImage(sessionID: "s1", prompt: "A lighthouse", model: model, modelName: name, providerName: "OpenAI", billing: billing,
                       costUSD: cost, status: status)
    }

    @Test func eachStateHasItsOwnTitle() {
        #expect(Self.card(.waitingForApproval).cardTitle == "Make this picture with GPT Image 2?")
        #expect(Self.card(.generating).cardTitle == "Making a picture with GPT Image 2")
        #expect(Self.card(.saved).cardTitle == "Picture by GPT Image 2")
        #expect(Self.card(.failed("Overloaded")).cardTitle == "No picture was made")
        #expect(Self.card(.denied).cardTitle == "Picture rejected")
        #expect(Self.card(.needsModel, name: "").cardTitle == "No image model is set")
        #expect(Self.card(.needsModel, name: "Gemini 3 Pro Image").cardTitle == "Gemini 3 Pro Image is not available")
        #expect(Self.card(.generating, name: "").cardTitle == "Making a picture with the image model")
    }

    @Test func theCostShowsOnlyWhenItIsKnown() {
        #expect(Self.card(.saved, cost: 0.04).costLabel == "$0.04")
        #expect(Self.card(.saved, cost: 0.001).costLabel == "<$0.01")
        // A free model, or a provider that charged nothing, says Free once the picture is there.
        #expect(Self.card(.saved, billing: .free).costLabel == "Free")
        #expect(Self.card(.saved, cost: 0).costLabel == "Free")
        #expect(Self.card(.generating, billing: .free).costLabel == nil)
        // A provider that did not say: nothing, rather than a guess.
        #expect(Self.card(.saved).costLabel == nil)
        var saved = Self.card(.saved)
        #expect(saved.fileLabel == nil)
        saved.format = "PNG"
        #expect(saved.fileLabel == "PNG")
        saved.byteCount = 1_363_149
        #expect(saved.fileLabel == "PNG, 1.3 MB")
    }

    @Test func cardsGoUnderTheRowOfTheirItemOrAtTheEnd() {
        let items: [TranscriptItem] = [
            .user(id: "u1", text: "Make a picture", date: Date()),
            .tool(ToolCallInfo(id: "t1", name: "read", title: "a.swift", status: .succeeded)),
            .tool(ToolCallInfo(id: "t2", name: "mcp__ensemble__generate_image", title: "generate_image", status: .succeeded)),
            .agentText(id: "a1", text: "Done", agentID: nil, streaming: false),
        ]
        let blocks = TranscriptViewMode.normal.blocks(items, resolutions: [:])
        var inGroup = Self.card(.saved)
        inGroup.anchorItemID = "t2"
        var onReply = Self.card(.saved)
        onReply.anchorItemID = "a1"
        var unknown = Self.card(.saved)
        unknown.anchorItemID = "not-loaded"
        let none = Self.card(.saved)
        let placed = TranscriptCardPlacement.place([inGroup, onReply, unknown, none], in: blocks) { $0.anchorItemID }
        // The tool calls fold into one activity row: the card goes under that row.
        let group = blocks.first { $0.contains(itemID: "t2") }
        #expect(placed.anchored[group?.id ?? ""]?.map(\.id) == [inGroup.id])
        #expect(placed.anchored["a1"]?.map(\.id) == [onReply.id])
        #expect(placed.trailing.map(\.id) == [unknown.id, none.id])
    }
}

#if os(macOS)
import AppKit

/// Escape closes a conversation's popovers (the picture card's model list, the reply's Second opinion list) and goes
/// no further, so Session > Stop, which is a bare Escape too, never sees it. Only a bare Escape.
@Suite struct PopoverEscapeTests {
    @Test func onlyABareEscapeClosesThePopover() {
        #expect(PopoverEscapeMonitor.closes(keyCode: 53, modifiers: []))
        #expect(PopoverEscapeMonitor.closes(keyCode: 53, modifiers: [.capsLock, .numericPad]))
        for modifier: NSEvent.ModifierFlags in [.command, .option, .control, .shift] {
            #expect(!PopoverEscapeMonitor.closes(keyCode: 53, modifiers: modifier), "\(modifier)")
        }
        #expect(!PopoverEscapeMonitor.closes(keyCode: 36, modifiers: []), "Return")
        #expect(!PopoverEscapeMonitor.closes(keyCode: 0, modifiers: []), "a")
    }
}
#endif
