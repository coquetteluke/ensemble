import Foundation
import Testing
@testable import EnsembleKit

/// What the pace hint shows after its button was pressed: a failure keeps the offer to try again, and the result goes
/// once it is no longer true or no longer matters.
@Suite struct PlanPaceDisplayTests {
    private let sonnet = PlanPaceAdvice(model: ModelRef(providerID: "claude-code", id: "sonnet"), name: "Sonnet 5.5")
    private let haiku = PlanPaceAdvice(model: ModelRef(providerID: "claude-code", id: "haiku"), name: "Haiku 5")

    @Test func beforeAnyPressTheOfferShowsWhileThereIsOne() {
        #expect(PlanPaceDisplay.of(advice: sonnet, outcome: nil, limitWarns: true, nextModelName: "Opus 5.5")
                == .offer(sonnet, afterFailure: false))
        #expect(PlanPaceDisplay.of(advice: nil, outcome: nil, limitWarns: false, nextModelName: "Opus 5.5") == .nothing)
    }

    @Test func aFailedChangeKeepsTheOfferWithItsButtonToTryAgain() {
        #expect(PlanPaceDisplay.of(advice: sonnet, outcome: .failed, limitWarns: true, nextModelName: "Opus 5.5")
                == .offer(sonnet, afterFailure: true))
        // Once nothing is offered any more (the limit stopped warning), the failure is not shown either.
        #expect(PlanPaceDisplay.of(advice: nil, outcome: .failed, limitWarns: false, nextModelName: "Opus 5.5") == .nothing)
    }

    @Test func theResultShowsWhileALimitWarnsAndTheNextMessageUsesThatModel() {
        // After the switch the session is on Sonnet; the hint for Sonnet would offer Haiku, but the result comes first.
        #expect(PlanPaceDisplay.of(advice: haiku, outcome: .nextMessageUses("Sonnet 5.5"), limitWarns: true,
                                   nextModelName: "Sonnet 5.5") == .result(name: "Sonnet 5.5"))
        #expect(PlanPaceDisplay.of(advice: nil, outcome: .nextMessageUses("Sonnet 5.5"), limitWarns: true,
                                   nextModelName: "Sonnet 5.5") == .result(name: "Sonnet 5.5"))
    }

    @Test func theResultGoesWhenTheLimitStopsWarning() {
        #expect(PlanPaceDisplay.of(advice: nil, outcome: .nextMessageUses("Sonnet 5.5"), limitWarns: false,
                                   nextModelName: "Sonnet 5.5") == .nothing)
    }

    @Test func theResultGoesWhenTheNextMessageUsesAnotherModelNow() {
        // The model was changed again somewhere else: "Next message uses Sonnet 5.5" would be false.
        #expect(PlanPaceDisplay.of(advice: sonnet, outcome: .nextMessageUses("Sonnet 5.5"), limitWarns: true,
                                   nextModelName: "Opus 5.5") == .offer(sonnet, afterFailure: false))
    }
}
