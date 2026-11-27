#if os(macOS)
import Foundation
import Testing
@testable import EnsembleKit

/// Where routed text says which model wrote it: the pull request form after Write description, and the session
/// title's tooltip in the title bar.
@MainActor @Suite struct WrittenByTraceTests {
    private let remote = GitHubRemote(host: "github.com", owner: "acme", name: "widgets")

    private func controller(trace: @escaping @MainActor () -> String?,
                            draft: @escaping @MainActor () throws -> GitHubPullRequestText) -> GitHubPullRequestController {
        var hooks = GitHubSessionHooks.inert(directory: "/tmp/widgets", title: "Fix the README")
        hooks.draftDescription = { _ in try draft() }
        hooks.descriptionTrace = trace
        let local = GitHubLocalRepo(root: "/tmp/widgets", branch: "ensemble/readme", remoteName: "origin", remote: remote,
                                    defaultBranch: "main")
        return .preview(state: .noPullRequest(branch: "ensemble/readme", base: "main"), local: local,
                        form: GitHubPullRequestForm(title: "Fix the README", base: "main", head: "ensemble/readme", remote: remote),
                        hooks: hooks)
    }

    @Test func writeDescriptionSaysWhichModelWroteTheText() async {
        let controller = controller(trace: { "Written by Qwen 2.5 Coder" },
                                    draft: { GitHubPullRequestText(title: "Fix the README name", body: "Renames the app.") })
        #expect(controller.descriptionWriter == nil, "nothing is said before Write description")
        await controller.writeDescription()
        #expect(controller.form?.body == "Renames the app.")
        #expect(controller.descriptionWriter == "Written by Qwen 2.5 Coder")
        controller.cancelPullRequest()
        #expect(controller.descriptionWriter == nil, "a closed form forgets it")
    }

    @Test func noRoutedModelOrAFailedWriteSaysNothing() async {
        let unrouted = controller(trace: { nil }, draft: { GitHubPullRequestText(title: "T", body: "B") })
        await unrouted.writeDescription()
        #expect(unrouted.form?.body == "B" && unrouted.descriptionWriter == nil)

        let failing = controller(trace: { "Written by Qwen 2.5 Coder" }, draft: { throw GitHubError("The session is closed") })
        await failing.writeDescription()
        #expect(failing.formError?.contains("The session is closed") == true)
        #expect(failing.descriptionWriter == nil)
    }

    @Test func theTitlesTooltipNamesTheModelWithItsOwnCapitals() {
        #expect(RoutedJobTrace.renameHelp(nil) == "Rename")
        let trace = RoutedJobTrace(task: .sessionTitles, model: ModelRef(providerID: "ollama", id: "qwen2.5-coder:7b"),
                                   modelName: "Qwen 2.5 Coder")
        #expect(RoutedJobTrace.renameHelp(trace) == "Rename. Title written by Qwen 2.5 Coder")
        let fellBack = RoutedJobTrace(task: .sessionTitles, model: nil, modelName: "Claude Haiku", failedModelName: "Mock 1")
        #expect(RoutedJobTrace.renameHelp(fellBack) == "Rename. Title written by Claude Haiku. Mock 1 did not answer.")
    }
}
#endif
