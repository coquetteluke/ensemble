import Foundation
import Testing
@testable import EnsembleKit

/// Gemini on the Google AI plan runs through Antigravity, which cannot make a picture for Ensemble's image tool
/// (`AntigravityImageCaptureTests`). The image row in Settings says so while Antigravity is signed in, and always says
/// how to get Gemini's image models while none can run.
@Suite struct GeminiPicturesTests {
    static let flash = ModelInfo(ref: ModelRef(providerID: "antigravity", id: "gemini-3.8-flash"), name: "Gemini 3.8 Flash",
                                 providerName: "Gemini (your Google AI subscription)")
    static let sonnet = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "sonnet"), name: "Sonnet", providerName: "Claude")
    static let grok = ImageModel(ref: ModelRef(providerID: "opencode", id: "grok-imagine-image-2.0"), name: "Grok Imagine Image 2.0",
                                 providerName: "OpenCode", billing: .free)
    static let geminiImage = ImageModel(ref: ModelRef(providerID: "google", id: "gemini-3-pro-image"), name: "Gemini 3 Pro Image",
                                        providerName: "Google")

    @Test func thePlanCountsOnlyWhenAntigravityListsAModelThatCanRun() {
        #expect(GeminiPictures.planIsReady(chatModels: [Self.sonnet, Self.flash]))
        var signedOut = Self.flash
        signedOut.available = false
        #expect(!GeminiPictures.planIsReady(chatModels: [Self.sonnet, signedOut]))
        #expect(!GeminiPictures.planIsReady(chatModels: [Self.sonnet]))
        // A Gemini model through another provider is not the plan.
        let keyed = ModelInfo(ref: ModelRef(providerID: "google", id: "gemini-3.8-flash"), name: "Gemini 3.8 Flash", providerName: "Google")
        #expect(!GeminiPictures.planIsReady(chatModels: [keyed]))
    }

    @Test func withAntigravitySignedInTheRowSaysWhyThePlansGeminiIsNotOffered() throws {
        let note = try #require(GeminiPictures.imageRowNote(imageModels: [Self.grok], chatModels: [Self.flash]))
        #expect(note.contains(GeminiPictures.planCannotMakePictures))
        #expect(note.hasSuffix(GeminiPictures.addKey))
        #expect(!note.contains("No model that makes pictures is set up"))
    }

    @Test func withoutAntigravityTheRowOnlySaysHowToGetGeminisImageModels() {
        #expect(GeminiPictures.imageRowNote(imageModels: [Self.grok], chatModels: [Self.sonnet]) == GeminiPictures.addKey)
        let none = GeminiPictures.imageRowNote(imageModels: [], chatModels: [Self.sonnet])
        #expect(none == "No model that makes pictures is set up. Image models appear here once a provider that has them is "
            + "added under Accounts. " + GeminiPictures.addKey)
        // A model without its key does not count as set up.
        var keyless = Self.grok
        keyless.available = false
        #expect(GeminiPictures.imageRowNote(imageModels: [keyless], chatModels: []) == none)
    }

    @Test func aGoogleImageModelThatCanRunNeedsNoNoteAndLoadingShowsNone() {
        #expect(GeminiPictures.imageRowNote(imageModels: [Self.grok, Self.geminiImage], chatModels: [Self.flash]) == nil)
        #expect(GeminiPictures.imageRowNote(imageModels: nil, chatModels: [Self.flash]) == nil)
        // A Google image model still waiting for its key leaves the note up.
        var keyless = Self.geminiImage
        keyless.available = false
        let note = GeminiPictures.imageRowNote(imageModels: [Self.grok, keyless], chatModels: [Self.flash])
        #expect(note?.contains(GeminiPictures.planCannotMakePictures) == true)
    }

    @Test func theTextsHaveNoEmDashes() {
        for text in [GeminiPictures.planCannotMakePictures, GeminiPictures.addKey,
                     GeminiPictures.imageRowNote(imageModels: [], chatModels: [Self.flash]) ?? ""] {
            #expect(!text.contains("\u{2014}"), "\(text)")
        }
    }
}
