#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// Helper sessions and the usage ledger against the real OpenCode service with the mock model: no keys, no cost.
/// Runs only with `ENSEMBLE_LIVE_TESTS=1` (see `scripts/test-live.sh`).
///
/// The ledger books a session it sees for the first time in full, and the store now looks at a session one last time
/// before it is removed. Both are only right if the engine behaves as checked here: a copy of a session starts from
/// nothing (not from the totals of the session it was copied from), and a helper's usage reaches the store before the
/// news that its session was deleted.
@MainActor
@Suite(.serialized, .enabled(if: LiveConfig.enabled))
struct UsageHelperLiveTests {
    static let mock = ModelRef(providerID: "mock", id: "mock-1")

    @Test func aCopyOfASessionStartsWithNoUsageAndThenCountsOnlyItsOwn() async throws {
        let h = try await LiveHarness.start()
        do {
            let session = try await h.createSession(.ask)
            #expect(try await h.run(session.id, "hello there") == "succeeded")
            let source = try #require(try await h.client.listSessions().first { $0.id == session.id })
            #expect(source.usage.inputTokens > 0)

            // `POST /api/session/{id}/fork`: what commit message and pull request drafts and side questions run in.
            let fork = try await h.client.fork(session.id, atMessageID: nil)
            h.track(fork.id)
            #expect(fork.usage == .zero, "a copy does not start with the usage of the session it was copied from")
            #expect(try await h.client.listSessions().first { $0.id == fork.id }?.usage == .zero)

            let mark = await h.recorder.mark()
            try await h.client.prompt(fork.id, text: "hello there", files: [])
            #expect(try await h.waitForEnd(of: fork.id, after: mark) == "succeeded")
            let reported = await h.recorder.all().compactMap { event -> Usage? in
                if case .usageUpdated(let id, let usage) = event, id == fork.id { return usage }
                return nil
            }
            let last = try #require(reported.last)
            #expect(last.inputTokens > 0)
            // One turn of its own: had it started from the source's totals it would be at twice the source or more.
            #expect(last.inputTokens < source.usage.inputTokens * 2)
            #expect(try await h.client.listSessions().first { $0.id == fork.id }?.usage == last)
        } catch {
            await h.cleanup()
            throw error
        }
        await h.cleanup()
    }

    @Test func aOneShotHelperRunIsCountedAlthoughItsSessionIsDeletedAtOnce() async throws {
        let h = try await LiveHarness.start()
        do {
            // A store on the live client, fed by its own event stream (without `start()`, which would touch every
            // session on the service). `seen` holds each event once the store has applied it.
            let store = SessionStore(engine: h.client)
            store.seed(StoreSeed())
            let seen = EventRecorder()
            let stream = h.client.events()
            let feed = Task { @MainActor in
                for await event in stream {
                    store.apply(event)
                    await seen.append(event)
                }
            }
            defer { feed.cancel() }
            _ = try await seen.waitFor("the store's event stream to connect", timeout: 10) { $0 == .other(type: "server.connected") }
            let tracker = UsageTracker(storage: InMemoryUsageStorage())
            tracker.attach(to: store, sampling: false)
            #expect(tracker.ledger.entries.isEmpty)

            // What a second opinion and ask_agent do: a session, one prompt, the answer, and the session is deleted.
            let result = await OneShotPromptRunner.run(api: h.client, directory: h.path, model: Self.mock, prompt: "hello there",
                                                       onSessionCreated: { id in h.track(id) })
            var answer = ""
            if case .answered(let text) = result { answer = text }
            #expect(!answer.isEmpty, "the helper did not answer: \(result)")
            let deleted = try await seen.waitFor("the helper session to be deleted") {
                if case .sessionDeleted = $0 { true } else { false }
            }
            var helperID = ""
            if case .sessionDeleted(let id) = deleted { helperID = id }
            #expect(store.session(helperID) == nil)

            let entry = try #require(tracker.ledger.entries.first { $0.sessionID == helperID }, "the helper's use is in the ledger")
            #expect(entry.usage.inputTokens > 0)
            #expect(entry.usage.outputTokens > 0)
            #expect(entry.providerID == "mock")
            #expect(entry.modelID == "mock-1")
            #expect(tracker.ledger.entries.count == 1)
        } catch {
            await h.cleanup()
            throw error
        }
        await h.cleanup()
    }
}
#endif
