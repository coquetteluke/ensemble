import Foundation
import Testing
@testable import EnsembleKit

/// The fit rules: what a model cannot do with what is about to be sent, and the model to use instead.
@Suite struct ModelFitTests {
    // The models on this Mac on 2026-11-27, with the facts OpenCode reports for them, and three cloud models.
    static let qwenBase = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b-base"), name: "qwen2.5-coder:7b-base",
                                    providerName: "Ollama", contextLimit: 32_768, supportsTools: false, inputKinds: ["text"])
    static let qwenSmallBase = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:3b-base"), name: "qwen2.5-coder:3b-base",
                                         providerName: "Ollama", contextLimit: 32_768, supportsTools: false, inputKinds: ["text"])
    static let qwen = ModelInfo(ref: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"), name: "qwen2.5-coder:7b",
                                providerName: "Ollama", contextLimit: 32_768, supportsTools: true, inputKinds: ["text"])
    static let gemma = ModelInfo(ref: ModelRef(providerID: "lmstudio", id: "gemma-4-12b-it"), name: "Gemma 4 12B Instruct",
                                 providerName: "LM Studio", contextLimit: 16_384, supportsTools: true, inputKinds: ["text", "image"])
    static let opus = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "opus"), name: "Opus 5.5",
                                providerName: "Claude", contextLimit: 1_000_000, supportsTools: true, inputKinds: ["text", "image"])
    static let haiku = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "haiku"), name: "Haiku 5.5",
                                 providerName: "Claude", contextLimit: 200_000, supportsTools: true, inputKinds: ["text", "image"])
    static let qwenCloud = ModelInfo(ref: ModelRef(providerID: "alibaba", id: "qwen3-vl-max"), name: "Qwen3 VL Max",
                                     providerName: "Alibaba", contextLimit: 262_144, supportsTools: true, inputKinds: ["text", "image"])
    /// A custom server that reports nothing about its model.
    static let unknown = ModelInfo(ref: ModelRef(providerID: "custom", id: "mystery"), name: "Mystery", providerName: "Custom")

    static let all = [qwenSmallBase, qwen, qwenBase, gemma, opus, haiku]

    private func request(_ use: ModelUse = .agentSession, pictures: Bool = false, tokens: Int? = nil) -> ModelFitRequest {
        ModelFitRequest(use: use, hasPictures: pictures, conversationTokens: tokens)
    }

    // MARK: Problems

    @Test func aModelWithoutToolsCannotBeAnAgentOrARoomMember() {
        #expect(ModelFit.problems(for: Self.qwenBase, sending: request(.agentSession)) == [.noTools])
        #expect(ModelFit.problems(for: Self.qwenBase, sending: request(.roomMember)) == [.noTools])
        #expect(ModelFit.problems(for: Self.qwen, sending: request(.agentSession)).isEmpty)
    }

    @Test func aHelperNeedsNoTools() {
        #expect(ModelFit.problems(for: Self.qwenBase, sending: request(.helper)).isEmpty)
        #expect(!ModelUse.helper.needsTools)
        #expect(ModelUse.agentSession.needsTools)
        #expect(ModelUse.roomMember.needsTools)
    }

    @Test func aPictureNeedsAModelThatReadsPictures() {
        #expect(ModelFit.problems(for: Self.qwen, sending: request(pictures: true)) == [.cannotReadPictures])
        #expect(ModelFit.problems(for: Self.gemma, sending: request(pictures: true)).isEmpty)
        // No picture attached: what the model reads does not matter.
        #expect(ModelFit.problems(for: Self.qwen, sending: request(pictures: false)).isEmpty)
        // The engine's word for a picture, in any case.
        var shouting = Self.qwen
        shouting.inputKinds = ["TEXT", "Image"]
        #expect(ModelFit.problems(for: shouting, sending: request(pictures: true)).isEmpty)
    }

    @Test func aConversationLongerThanTheWindowIsNamedWithItsNumbers() {
        #expect(ModelFit.problems(for: Self.qwen, sending: request(tokens: 46_000)) == [.conversationTooLong(used: 46_000, window: 32_768)])
        // Exactly the window still fits, one token more does not.
        #expect(ModelFit.problems(for: Self.qwen, sending: request(tokens: 32_768)).isEmpty)
        #expect(ModelFit.problems(for: Self.qwen, sending: request(tokens: 32_769)) == [.conversationTooLong(used: 32_769, window: 32_768)])
        #expect(ModelFit.problems(for: Self.opus, sending: request(tokens: 46_000)).isEmpty)
    }

    @Test func unknownFactsAreNeverAProblem() {
        // Nothing reported: tools, pictures and the window are all unknown.
        #expect(ModelFit.problems(for: Self.unknown, sending: request(.agentSession, pictures: true, tokens: 5_000_000)).isEmpty)
        // An unknown conversation length is no problem for a small window.
        #expect(ModelFit.problems(for: Self.qwen, sending: request(tokens: nil)).isEmpty)
        // A window of zero is "not reported", not "nothing fits".
        var noWindow = Self.qwen
        noWindow.contextLimit = 0
        #expect(ModelFit.problems(for: noWindow, sending: request(tokens: 10)).isEmpty)
    }

    @Test func severalProblemsComeMostLimitingFirst() {
        let found = ModelFit.problems(for: Self.qwenBase, sending: request(pictures: true, tokens: 40_000))
        #expect(found == [.noTools, .cannotReadPictures, .conversationTooLong(used: 40_000, window: 32_768)])
        #expect(found.map(\.kind) == [.noTools, .cannotReadPictures, .conversationTooLong])
    }

    // MARK: Alternatives

    @Test func theSameMakerComesFirstAndTheSameProviderBeforeAnother() {
        // qwen2.5-coder:7b-base cannot use tools; qwen2.5-coder:7b (same maker, same provider) can.
        let pick = ModelFit.alternative(to: .noTools, for: Self.qwenBase, sending: request(), among: Self.all + [Self.qwenCloud],
                                        appDefault: Self.opus.ref)
        #expect(pick?.ref == Self.qwen.ref)
        // With the cloud Qwen listed first, the one on the same provider still wins.
        let reordered = ModelFit.alternative(to: .noTools, for: Self.qwenBase, sending: request(),
                                             among: [Self.qwenCloud] + Self.all, appDefault: Self.opus.ref)
        #expect(reordered?.ref == Self.qwen.ref)
    }

    @Test func aSameMakerModelOnAnotherProviderBeatsTheAppDefault() {
        // No Qwen on this Mac reads pictures; the cloud one does.
        let pick = ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: request(pictures: true),
                                        among: Self.all + [Self.qwenCloud], appDefault: Self.opus.ref)
        #expect(pick?.ref == Self.qwenCloud.ref)
    }

    @Test func withoutASameMakerModelTheAppDefaultIsOffered() {
        let pick = ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: request(pictures: true),
                                        among: Self.all, appDefault: Self.opus.ref)
        #expect(pick?.ref == Self.opus.ref)
        // The variant of the default (an effort level) does not hide it.
        let withVariant = ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: request(pictures: true),
                                               among: Self.all, appDefault: ModelRef(providerID: "claude-code", id: "opus", variant: "high"))
        #expect(withVariant?.ref == Self.opus.ref)
    }

    @Test func nothingIsOfferedWhenNeitherFits() {
        // Gemma reads pictures and is listed, but it is neither the same maker nor the app default.
        #expect(ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: request(pictures: true),
                                     among: Self.all, appDefault: nil) == nil)
        // The app default is the model itself.
        #expect(ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: request(pictures: true),
                                     among: Self.all, appDefault: Self.qwen.ref) == nil)
        // The app default has the same problem.
        #expect(ModelFit.alternative(to: .noTools, for: Self.qwenBase, sending: request(),
                                     among: [Self.qwenBase, Self.qwenSmallBase], appDefault: Self.qwenSmallBase.ref) == nil)
    }

    @Test func aModelThatCannotRunNowIsNotOffered() {
        var asleep = Self.qwen
        asleep.available = false
        #expect(ModelFit.alternative(to: .noTools, for: Self.qwenBase, sending: request(),
                                     among: [Self.qwenBase, asleep], appDefault: nil) == nil)
        var signedOut = Self.opus
        signedOut.available = false
        #expect(ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: request(pictures: true),
                                     among: [Self.qwen, signedOut], appDefault: signedOut.ref) == nil)
    }

    @Test func anAlternativeMustBeKnownToSolveTheProblem() {
        // A model that reports nothing may or may not read pictures: that is not enough to send someone to it.
        var silentDefault = Self.unknown
        silentDefault.contextLimit = nil
        #expect(ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: request(pictures: true),
                                     among: [Self.qwen, silentDefault], appDefault: silentDefault.ref) == nil)
        #expect(ModelFit.alternative(to: .noTools, for: Self.qwenBase, sending: request(),
                                     among: [Self.qwenBase, silentDefault], appDefault: silentDefault.ref) == nil)
        #expect(ModelFit.alternative(to: .conversationTooLong(used: 40_000, window: 32_768), for: Self.qwen,
                                     sending: request(tokens: 40_000), among: [Self.qwen, silentDefault],
                                     appDefault: silentDefault.ref) == nil)
    }

    @Test func anAlternativeMustNotHaveAnotherProblemWithTheSameMessage() {
        // Gemma reads the picture, but its 16k window is smaller than this 20k conversation.
        let wanted = request(pictures: true, tokens: 20_000)
        #expect(ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: wanted,
                                     among: [Self.qwen, Self.gemma], appDefault: Self.gemma.ref) == nil)
        // Without the long conversation it is fine.
        #expect(ModelFit.alternative(to: .cannotReadPictures, for: Self.qwen, sending: request(pictures: true, tokens: 9_000),
                                     among: [Self.qwen, Self.gemma], appDefault: Self.gemma.ref)?.ref == Self.gemma.ref)
    }

    @Test func aLongConversationIsSentToAModelWithRoomForIt() {
        let problem = ModelFitProblem.conversationTooLong(used: 300_000, window: 200_000)
        // Haiku is the same maker as Opus but has the same 200k window problem; Opus fits.
        var smallOpus = Self.opus
        smallOpus.contextLimit = 200_000
        var bigFable = ModelInfo(ref: ModelRef(providerID: "claude-code", id: "claude-fable-5-2"), name: "Fable 5.2",
                                 providerName: "Claude", contextLimit: 1_000_000, supportsTools: true, inputKinds: ["text", "image"])
        let pick = ModelFit.alternative(to: problem, for: smallOpus, sending: request(tokens: 300_000),
                                        among: [smallOpus, Self.haiku, bigFable], appDefault: nil)
        #expect(pick?.ref == bigFable.ref)
        bigFable.contextLimit = 300_000
        #expect(ModelFit.alternative(to: problem, for: smallOpus, sending: request(tokens: 300_000),
                                     among: [smallOpus, Self.haiku, bigFable], appDefault: nil)?.ref == bigFable.ref)
        bigFable.contextLimit = 299_999
        #expect(ModelFit.alternative(to: problem, for: smallOpus, sending: request(tokens: 300_000),
                                     among: [smallOpus, Self.haiku, bigFable], appDefault: nil) == nil)
    }

    @Test func anUnrecognisedMakerFallsBackToTheSameProvider() {
        let plain = ModelInfo(ref: ModelRef(providerID: "opencode", id: "big-pickle"), name: "Big Pickle", providerName: "OpenCode Zen",
                              contextLimit: 200_000, supportsTools: true, inputKinds: ["text"])
        let sees = ModelInfo(ref: ModelRef(providerID: "opencode", id: "beam-vl"), name: "Beam VL", providerName: "OpenCode Zen",
                             contextLimit: 200_000, supportsTools: true, inputKinds: ["text", "image"])
        #expect(ModelCatalog.identity(of: plain).maker == nil)
        let pick = ModelFit.alternative(to: .cannotReadPictures, for: plain, sending: request(pictures: true),
                                        among: [plain, Self.opus, sees], appDefault: Self.opus.ref)
        #expect(pick?.ref == sees.ref)
    }

    // MARK: Words

    @Test func eachSentenceNamesTheModelAndWhatWillNotWork() {
        #expect(ModelFit.sentence(for: .noTools, modelName: "qwen2.5-coder:7b-base", use: .agentSession)
                == "qwen2.5-coder:7b-base cannot use tools, so it cannot work as an agent.")
        #expect(ModelFit.sentence(for: .noTools, modelName: "qwen2.5-coder:7b-base", use: .roomMember)
                == "qwen2.5-coder:7b-base cannot use tools, so it cannot work as an agent in a room.")
        #expect(ModelFit.sentence(for: .cannotReadPictures, modelName: "qwen2.5-coder:7b", use: .agentSession)
                == "qwen2.5-coder:7b cannot read pictures.")
        #expect(ModelFit.sentence(for: .conversationTooLong(used: 46_000, window: 32_768), modelName: "qwen2.5-coder:7b", use: .agentSession)
                == "This conversation is longer than qwen2.5-coder:7b can read (46k of 32.8k tokens).")
    }

    @Test func sentencesAreOneSentenceWithoutADash() {
        let problems: [ModelFitProblem] = [.noTools, .cannotReadPictures, .conversationTooLong(used: 1_200_000, window: 1_000_000)]
        for problem in problems {
            for use in ModelUse.allCases {
                let text = ModelFit.sentence(for: problem, modelName: "Opus 5.5", use: use)
                #expect(text.hasSuffix("."), "\(text)")
                #expect(!text.contains("\u{2014}") && !text.contains("\u{2013}"), "\(text)")
                // The only full stops are inside numbers and names, and the one at the end.
                #expect(!text.dropLast().contains(". "), "\(text)")
            }
        }
    }

    @Test func sendingCanStillWorkExceptWithoutTools() {
        #expect(!ModelFit.canSendAnyway(.noTools))
        #expect(ModelFit.canSendAnyway(.cannotReadPictures))
        #expect(ModelFit.canSendAnyway(.conversationTooLong(used: 2, window: 1)))
    }

    @Test func warningsCarryTheSentenceTheAlternativeAndWhetherSendingCanWork() {
        let warnings = ModelFit.warnings(for: Self.qwenBase, sending: request(pictures: true), among: Self.all, appDefault: Self.opus.ref)
        #expect(warnings.map(\.problem) == [.noTools, .cannotReadPictures])
        #expect(warnings[0].model == Self.qwenBase.ref)
        #expect(warnings[0].sentence == "qwen2.5-coder:7b-base cannot use tools, so it cannot work as an agent.")
        #expect(warnings[0].canSendAnyway == false)
        // qwen2.5-coder:7b can use tools but cannot read the picture either, so it is not offered for this message.
        #expect(warnings[0].alternative?.ref == Self.opus.ref)
        #expect(warnings[1].sentence == "qwen2.5-coder:7b-base cannot read pictures.")
        #expect(warnings[1].canSendAnyway)
        #expect(warnings[1].alternative?.ref == Self.opus.ref)
        #expect(Set(warnings.map(\.id)).count == 2)
        // A model that fits has nothing to say.
        #expect(ModelFit.warnings(for: Self.opus, sending: request(pictures: true, tokens: 500_000), among: Self.all, appDefault: nil).isEmpty)
    }
}
