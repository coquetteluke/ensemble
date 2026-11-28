# Handoff: Claude to Gemini (2026-11-27)

The session that built this round ran out of Luke's weekly Claude plan allowance, so Luke hands the rest to Gemini in Antigravity, on the Google AI Pro plan he took out on the evening of 2026-11-27 (his earlier Google AI plan had ended the same day). This note is what you need. Work in the order below.

## Start here
1. Read `CLAUDE.md` (repo rules), `docs/DESIGN.md`, the newest entry at the top of `docs/PROGRESS.md`, then this file and `docs/handoff/2026-11-27-bugs-left.md`.
2. This round's work is on `main` at GitHub and GitLab (`651e222`, pushed and installed in /Applications on 2026-11-27). The main checkout at `~/Ensemble` may still be behind: run `git status` there, then `git pull --ff-only origin main`. This updated note is one local commit on the branch `claude/local-models-task-routing` after `651e222`: `git merge --ff-only claude/local-models-task-routing` brings it in.
3. The bug hunt behind `bugs-left.md`: report in `~/Bug Fixing/ensemble/2026-11-27-bug-hunt.md`, raw runs in `~/Bug Fixing/ensemble/runs/`, what each fix agent did in `~/Bug Fixing/ensemble/fix/batch*-result.json`, and the hunt and fix workflows in `~/Bug Fixing/workflows/` (`bug-hunt-ensemble.js`, `fix-ensemble.js`).

## Rules that matter most
- **Plan limits:** Google AI Pro has usage limits. Work one focused agent at a time; no wide multi-agent fan-outs (the hunt that made bugs-left.md used about 16 agents per round) unless Luke says yes to that size first. Report how far each part got if a limit stops you.
- **Google:** Luke is on Google AI Pro since 2026-11-27. Which Gemini models agy offers (and so what Ensemble's Gemini group can show) depends on that plan: read it from agy's own answers, never hard-code it. No live agy calls that spend the plan just to iterate; one probe per change is fine.
- **Also landing tonight:** a Plan / API key switch in the model picker (so Claude models can run on Luke's Anthropic API key). Check `git log` for it before touching `Apps/Mac/Composer/ModelPicker.swift` or `ModelPicker/ModelAccess.swift`.
- **No em dashes anywhere:** code, comments, UI text, docs, commits. Use commas, colons or full stops.
- **Plain-language commit messages,** no conventional-commit prefixes.
- **Never push** unless Luke asks for that push. His GitHub account was suspended once for pushing too fast: one repo per ask, about a day apart, never in a loop.
- **Nothing that looks like default macOS:** no stock menus, sheets, alerts, confirmation dialogs or extra windows. Use the app's own popovers (`Apps/Mac/Menus/`: `.appMenu`, `.secondaryClickAppMenu`, `menuPopover`), in-window questions and pages (`Apps/Mac/InWindow/`). Sizes through the theme's zoom (`theme.z`).
- **Escape and Stop (changed tonight):** Session > Stop is Command-period. A bare Escape stops the agent only from the message box, or when nothing in the window has the keyboard (`Apps/Mac/Main/StopKeys.swift`). Every popover, field and page handles its own Escape (`EscapeKeyMonitor`, `.escapeClosesPopover`; `EscapeKeyMonitor.leavesKeysAlone(for:)` keeps keys away from input-method text and open or save panels). Never give Stop a bare Escape again.
- **Anthropic:** only the unmodified `claude` binary; never read or store its OAuth tokens or keychain items, never the words "Claude Code" or Anthropic logos in the UI. **Google:** only the official `agy`; never call Google APIs directly or reuse agy's credentials. No live calls that spend Luke's plans unless he says yes to that call.
- **No secrets** in the repo, tests or logs. A commit hook blocks secret-shaped strings; never add an "allow" marker to get past it.
- **Disk is short:** delete build caches, derived data and scratch copies once a step no longer needs them.
- **iOS Simulators:** shut down any you boot (`xcrun simctl shutdown all`, then check `xcrun simctl list devices booted`).
- **Luke's style:** he reads on his phone. Lead with the result, keep it short, numbered steps, concrete times.

## How to build and test
- `xcodegen` after adding files under `Apps/`, then `xcodebuild -project Ensemble.xcodeproj -scheme Ensemble -destination 'platform=macOS' build` and `-scheme EnsembleRemote -destination 'generic/platform=iOS Simulator' build`.
- `cd Packages/EnsembleKit && swift test` (Swift Testing; about 2,160 tests). Known flaky under load: `TerminalLiveTests.shellPrintsColoursChangesFolderAndExitsCleanly` and `LocalModelRequestsTests.aTestThatCannotTellSavesNothing` (both pass on rerun). Rerun a single failing suite alone before calling it broken; never loosen a test.
- Snapshots: build the Mac app, then `<app>/Contents/MacOS/Ensemble --render-snapshots <dir> [--only <prefix>] [--zoom 150]`. Every check line it prints must be true. Look at the PNGs you changed, dark and light.
- Free live tests: `ENSEMBLE_LIVE_TESTS=1` (a private OpenCode server with the mock model in `tools/mock-llm/`). Switches that touch real things (`ENSEMBLE_LIVE_OLLAMA`, `ENSEMBLE_LIVE_LMSTUDIO`, `_CLAUDE`, `_ACP`, `_AGY`) only with Luke's yes.
- `scripts/install-mac.sh` builds the last commit and installs it into /Applications.

## Done in this round (on main)
- **Local models:** Settings > Local models (Ollama, LM Studio, llama.cpp, MLX, Jan, LocalAI, vLLM, KoboldCpp, text-generation-webui, GPT4All), Start buttons, added servers, "Add to OpenCode's config" (only Ensemble's own `ensemble-` entries, only on a click), Test tool calling, the picker's "On this Mac" group with honest notes. No real model turn ran: this Mac has no local chat model left (`ollama pull qwen2.5-coder:7b` and `ENSEMBLE_LIVE_OLLAMA=1` run the proof test when Luke wants it).
- **Task routing and pictures:** Settings > Models > Task routing (pictures, titles, commit and pull request text, second opinions, review each turn, describe pictures), picture cards, pictures on the phone. Gemini through Antigravity cannot make pictures for Ensemble (recorded in `docs/reference/antigravity-engine-notes.md`); the settings row says so.
- **Model fit, folder defaults, the app's own menus, in-window questions and pages, UI refinements,** and the Escape change above.
- **Bug hunt:** 271 bugs kept, 225 fixed or shown not to be bugs, 46 left in `bugs-left.md`.

## Fix first: the Gemini list in the model picker shows only 2 models

Luke, 2026-11-27, with a screenshot of the picker's Gemini group showing only "Gemini 4 Hydrogen" and "Gemini 3.8 Flash": "why does gemini only have 2 models? make sure the models stay up to date".

What the code and the recorded agy answers show (check before changing anything):
- The ACP engine builds its list from a catalog it probes from agy (`Packages/EnsembleKit/Sources/EnsembleKit/Engines/ACP/ACPEngineCore.swift`, `models()` and `currentCatalog()`, cached for 600 s; parsing in `ACPProtocol.swift` around line 123). The catalog's models seem to come from agy's model option, which lists base models only, with the effort levels as a separate option.
- agy's own `session/new` answer lists many more models under `models.availableModels` (see `Packages/EnsembleKit/Tests/EnsembleKitTests/Fixtures/acp/agy-config.jsonl` and `agy-ask-under-turbo.jsonl`): Gemini 4 Carbon (low, medium, high), Gemini 4 Argon (low, medium, high), Gemini 4 Hydrogen (low, medium, high, xhigh), Gemini 3.8 Flash (low, medium, high), gemini-pro-orchestrator and gemini-pro-orchestrator-argon, plus non-Google models agy offers (claude-opus-4-6-thinking, claude-sonnet-4-6, gpt-oss-120b-medium).

What to do:
1. Show every model agy offers on Luke's plan, one row per base model (Carbon, Argon, Hydrogen, 3.8 Flash, the orchestrators), with the low/medium/high/xhigh levels as the Effort control, not as separate rows. Decide with a test against the fixtures how `availableModels` maps to rows and efforts.
2. Models agy offers from other makers (Claude, GPT-OSS) go in the Gemini group only if they really run through agy on the Google plan; label them so it is clear they run through Antigravity, and never mix them up with the Claude engine's own models.
3. Check which models agy really accepts on Luke's plan before offering them: one `session/set_model` per model in a probe, no prompt sent (this costs no plan usage). A model agy refuses is not shown.
4. Keep every engine's list up to date without a release: never hard-code model lists. agy: probe at launch, when agy's version changes, when the picker opens (with the existing short cache) and about hourly. Claude: check whether its list is hard-coded (grep for ClaudeModels); if so, read it from the `claude` CLI where the CLI can tell, and at least refresh it when the CLI's version changes. OpenCode already lists its models through its API and follows its model.updated events.
5. Tests from the recorded fixtures (no live plan calls to iterate), snapshots of the picker with the full Gemini group, dark and light.

## Fix second: popovers that open slowly or look choppy

Luke, 2026-11-27, with a screenshot of the Notifications popover (bell in the sidebar header): some things he clicks on "feel like its running at a low fps", the notifications popover for example.

What to do:
1. Measure before changing anything. Build a Release configuration and record with Instruments (SwiftUI template plus Animation Hitches) while opening and closing each of the app's popovers and menus: Notifications (Apps/Mac/Attention/NotificationInbox.swift), the Command-K palette, the model picker, the app menus (Apps/Mac/Menus/: AppMenu, MenuPopover, SecondaryClick), the composer's mode, effort and prompt library menus, Keep awake, the side pane +, and the in-window questions (Apps/Mac/InWindow/). Write down which ones drop frames and where the time goes.
2. Likely causes to check, one by one, with numbers: work done on the main actor when a popover opens (reading, sorting or filtering lists, loading files, date formatting in a loop); views whose body reads a large @Observable store, so every store change redraws the whole popover; materials, blur and shadows redrawn every frame; custom transitions or animations stacked on SwiftUI's own popover animation; `.id(...)` or a changing identity that rebuilds the content while it animates; images decoded at full size.
3. Fix the causes, not the symptom: move work off the main actor or do it once before opening, narrow what each view observes, cache what does not change, drop extra animations. Keep the look exactly as it is (the app's own popovers, theme tokens, zoom).
4. Done when every popover and menu opens and closes with no dropped frames in Instruments on Luke's Mac at 120 Hz, the full test suite and both app builds pass, and a short before and after table (popover, frames dropped before, after) is in docs/PROGRESS.md.

## Then: the bugs left
Fix everything in `docs/handoff/2026-11-27-bugs-left.md`, one file group at a time, and mark each one there.

## Next project Luke asked about: Ensemble accounts, a website and sign-in on the iPhone

Luke's words (2026-11-27): accounts for Ensemble and its own website, "like Claude.ai, but for Ensemble", and "the app on the iPhone as well, like actual accounts people can log into".

### What is possible, and what is not
- **Possible (build this):** the website and the iPhone app are remotes for the user's own Mac. The Mac keeps running the engines (Claude through the unmodified `claude` binary, Gemini through the official `agy`, OpenCode with the user's own keys or local models). An account links the user's Mac, iPhones and browsers, replacing pairing codes, and the cloud relay carries their traffic end to end encrypted, so the server never sees code, prompts or keys.
- **Not possible:** agents that run on Ensemble's own servers without the user's Mac. Users' Claude and Google AI subscriptions cannot be run by a third-party service (and Ensemble's rules forbid touching those logins: never read or store the `claude` CLI's OAuth tokens, never reuse agy's credentials, never call Google APIs directly). A hosted version would need API keys only, plus a sandboxed machine per user for code and files: very costly and a large security surface. Do not build it.

### Build on what exists
- The cloud relay: design `docs/superpowers/specs/2026-11-18-cloud-relay-design.md`, plan `docs/superpowers/plans/2026-11-18-cloud-relay.md`, half built on branch `cloud-relay` (worktree `.claude/worktrees/cloud-relay`, progress log in its git-ignored `.superpowers/sdd/2026-11-18-cloud-relay/progress.md`). Finish it first: the account work sits on top of it.
- The iPhone remote protocol: `Packages/EnsembleKit/Sources/EnsembleKit/Remote/RemoteProtocol.swift` (every change stays compatible both ways with older phones and Macs: new fields optional, decode tests for old payloads). The web client speaks the same messages over a WebSocket through the relay.
- The Mac side of the remote: `Apps/Mac/RemoteWiring/MacRemoteHost.swift`, `Apps/Mac/Remote/RemoteControlController.swift`.

### Phases (each phase ends green, reviewed and committed before the next starts)
1. **Finish the cloud relay** per its plan (tasks in the order the plan gives).
2. **Account service** on the relay's platform (Cloudflare Workers with a database such as D1, or Durable Objects): accounts, devices per account, sign-in sessions, revoking a device. Sign-in by email link or passkeys. Sign in with Apple only if Luke joins the paid Apple Developer Program.
3. **End-to-end keys per account:** each device has its own key pair; a new device is approved from one already signed in (like Signal or iMessage), so a stolen account password alone cannot read anything. The relay stores only public keys and ciphertext.
4. **Mac app:** Settings > Remote gets "Sign in", shows the devices linked to the account with Remove, and keeps local pairing as an option.
5. **iPhone app:** sign in, pick the Mac, then everything works as today. Keep demo mode and the local pairing path.
6. **Web app** (its own folder, for example `web/`): session list, chat, the permission cards with Allow once and Reject, diffs, pictures, the Mac's model picker, usage. Same look as the Mac app (Ensemble's name, accent colour, icon; never Anthropic or Claude logos or the words "Claude Code"), no em dashes, labels that say exactly what a control does.
7. **Safety and running costs:** rate limits, abuse limits, logs that never hold content, account deletion that deletes everything.

Rough size: 3 to 5 weeks of steady work by agents, most of it in phases 2, 3 and 6.

### Decisions only Luke can make (ask before the phase that needs each)
- The domain name.
- The hosting account: Luke runs `npx wrangler login` himself, and nothing is deployed to Cloudflare until he says yes to that deploy.
- An email provider for sign-in links (an account and a sending domain).
- Whether to join the paid Apple Developer Program (Sign in with Apple, push notifications through Apple).
- Whether other people will use it. If yes: a privacy policy and terms, and the costs of running the relay for them.

## After that: UI consistency, then a last bug hunt
- Render every screen (dark and light, zoom 80, 100, 150) and make same-kind screens match. Start with the model selector everywhere it appears (message box, new session page, Settings > Models and Task routing, room agent pickers, the fit bar, the iPhone list): same names, groups, order, notes, effort control, spacing, fonts and colours. Fix it in the shared component.
- Finish with a bug hunt over everything changed since 2026-11-27, done like this one (a reader per part, a skeptic per part, keep only what survives, rounds until nothing new of high or medium severity), and fix what it keeps.
