import Foundation
import Testing
@testable import EnsembleKit

@Suite struct AntigravityAccountStateTests {
    @Test func withoutAgyTheRowSaysNotInstalledAndShowsNoNotes() {
        let state = AntigravityAccountState(installed: false, engineRunning: false, modelCount: 0)
        #expect(state.availability == .notInstalled)
        #expect(state.statusText == "Not installed")
        #expect(!state.isReady)
        // The row shows the install steps instead.
        #expect(state.notes.isEmpty)
    }

    @Test func notInstalledWinsEvenIfAnEngineOrModelsAreReported() {
        // agy was removed while Ensemble ran: the engine and its models are still listed until the next launch.
        let state = AntigravityAccountState(installed: false, engineRunning: true, signedIn: true, modelCount: 4)
        #expect(state.availability == .notInstalled)
        #expect(!state.isReady)
    }

    @Test func agyFoundAfterLaunchAsksForARestart() {
        let state = AntigravityAccountState(installed: true, engineRunning: false, modelCount: 0)
        #expect(state.availability == .needsRestart)
        #expect(state.statusText == "Restart needed")
        #expect(state.notes.count == 1)
        #expect(state.notes[0].contains("reopen Ensemble"))
    }

    @Test func modelsWithoutARunningEngineStillNeedARestart() {
        // Models can only come from the engine; a stale list must not read as ready.
        let state = AntigravityAccountState(installed: true, engineRunning: false, signedIn: true, modelCount: 3)
        #expect(state.availability == .needsRestart)
        #expect(!state.isReady)
    }

    @Test func aFailedSignInCheckSaysNotSignedInEvenWithModelsListed() {
        // The engine keeps listing its models, greyed out, while nobody is signed in.
        let state = AntigravityAccountState(installed: true, engineRunning: true, signedIn: false, modelCount: 5)
        #expect(state.availability == .notSignedIn)
        #expect(state.statusText == "Not signed in")
        #expect(!state.isReady)
        #expect(state.notes == ["Run agy in Terminal and sign in with your Google account, then press Check again."])
    }

    @Test func aCheckThatCouldNotRunShowsItsReason() {
        let state = AntigravityAccountState(installed: true, engineRunning: true, signedIn: nil,
                                            problem: "The agent did not start.", modelCount: 0)
        #expect(state.availability == .problem("The agent did not start."))
        #expect(state.statusText == "Could not check")
        #expect(state.notes == ["agy could not be checked: The agent did not start."])
    }

    @Test func aRunningEngineWithNoModelsAndNoReasonSaysSo() {
        let state = AntigravityAccountState(installed: true, engineRunning: true, signedIn: nil, problem: nil, modelCount: 0)
        #expect(state.availability == .noModels)
        #expect(state.statusText == "No models")
        #expect(!state.isReady)
        // An empty reason is no reason.
        #expect(AntigravityAccountState(installed: true, engineRunning: true, problem: "", modelCount: 0).availability == .noModels)
    }

    @Test func aSignedInEngineWithModelsIsReadyAndCountsThem() {
        let several = AntigravityAccountState(installed: true, engineRunning: true, signedIn: true, modelCount: 5)
        #expect(several.availability == .ready(models: 5))
        #expect(several.isReady)
        #expect(several.statusText == "Signed in")
        #expect(several.notes == ["5 Gemini models are in the model picker, on your Google AI plan."])

        let one = AntigravityAccountState(installed: true, engineRunning: true, signedIn: true, modelCount: 1)
        #expect(one.notes == ["1 Gemini model is in the model picker, on your Google AI plan."])
    }

    @Test func modelsWithAnUnknownSignInAreReadyButDoNotClaimASignIn() {
        let state = AntigravityAccountState(installed: true, engineRunning: true, signedIn: nil, modelCount: 2)
        #expect(state.availability == .ready(models: 2))
        #expect(state.statusText == "Ready")
        // Listed models outweigh an old problem: the agent answered since.
        let recovered = AntigravityAccountState(installed: true, engineRunning: true, signedIn: nil, problem: "timed out", modelCount: 2)
        #expect(recovered.availability == .ready(models: 2))
    }

    @Test func noStateClaimsGeminiIsUnavailableInThisVersion() {
        // The old row said so whenever agy was installed, although the engine was registered and running.
        for installed in [false, true] {
            for engineRunning in [false, true] {
                for signedIn in [nil, false, true] as [Bool?] {
                    for modelCount in [0, 1, 7] {
                        let state = AntigravityAccountState(installed: installed, engineRunning: engineRunning,
                                                            signedIn: signedIn, modelCount: modelCount)
                        let text = (state.notes + [state.statusText]).joined(separator: " ")
                        #expect(!text.contains("not available in this version"), "\(state)")
                    }
                }
            }
        }
    }
}
