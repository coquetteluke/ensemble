# Ensemble

**I AM IN DESPERATE NEED OF ACTUAL PROGRAMMERS. I HAVE NO IDEA HOW TO CODE. PLEASE, IF YOU KNOW HOW TO CODE, HELP ME!! I'M VERY SCARED OF SECURITY FLAWS!!**

**Code with several AI models at once, and let them work it out together.**

Ensemble is a native Mac app, with an iPhone remote, for coding with Claude, GPT, Grok, Gemini, or any model you have an API key for. Each model is a full coding agent with real tools. Put several on one project as equal teammates and let them debate a decision, or split a job and build it together while you watch every message they send each other.

> Status: early development (started November 17, 2026). Kinda ready for daily use. I use it. Progress: [docs/PROGRESS.md](docs/PROGRESS.md).

## Download

**[Download Ensemble for Mac](https://github.com/coquetteluke/ensemble/releases)** (Apple silicon, macOS 26 or later). No Xcode needed.

1. On the Releases page, download `Ensemble-<version>.dmg` and `SHA256SUMS`.
2. Open the disk image and double-click **Install Ensemble**. The installer copies Ensemble to Applications, downloads the engine for you, and opens the app. You do not need Homebrew or Xcode.
3. The [install guide](docs/INSTALL.md) has every step with pictures.

Prefer to let your AI assistant do it? The guide has [a prompt you can paste](docs/INSTALL.md#let-your-ai-assistant-install-it), and `scripts/install-ensemble.sh` installs everything from the terminal with no window.

macOS warns the first time you open the installer, because it is not notarized (that needs a paid Apple Developer account). The warning means Apple has not checked it, not that it is harmful. The guide [explains it and shows how to open the installer](docs/INSTALL.md#first-launch-the-macos-warning).

## What it does

- **Your subscriptions or your keys.** Use your Claude, ChatGPT, SuperGrok or Google AI subscription through each company's own official app or sign-in, or API keys for Anthropic, OpenAI, xAI, Google, OpenRouter, any OpenAI-compatible URL, or local models.
- **Teams of equal agents.** Pick a lead or none. Modes: Team (split the work, build in parallel, review each other), Debate (argue it out, then a verdict), Round table (agree on a plan, one builds, the rest review), or Solo.
- **See them talk.** Every message between agents shows up live, colour-coded by agent.
- **Subagents.** Any agent can start helpers for side tasks.
- **Familiar layout.** Session sidebar, chat with tool cards, a context panel (environment, context usage, outputs, connectors), split view.
- **Session Hub.** One screen that sorts every session into Needs you, Running, Finished and Old, so nothing waiting on you gets forgotten.
- **Permission modes.** Ask, Accept edits, Auto, Bypass.
- **Usage and spending caps** per agent and per provider.
- **Scheduled tasks.**
- **iPhone remote.** Watch and steer from anywhere over Tailscale. Pair by scanning one QR code.

## Built on OpenCode

The agent engine underneath is [OpenCode](https://github.com/anomalyco/opencode) (MIT), a mature open-source coding agent. Ensemble is a new front end and a multi-agent layer that talks to the OpenCode service through its HTTP API. It does not copy or modify OpenCode's code. Thank you to the OpenCode team.

Ensemble is not affiliated with Anthropic, OpenAI, xAI, Google or OpenCode. Its look is inspired by the Claude Code desktop app; the code, name and icon are its own.

## Requirements

To use the download, see [Download](#download) above. To build it yourself:

- macOS 26 or later, Xcode 27 to build
- [OpenCode](https://opencode.ai) 2.3 or later: `brew install opencode` (the installer and the app can also download it for you)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) to generate the Xcode project: `brew install xcodegen`
- API keys for the providers you want to use
- For the iPhone remote: iOS 26 and [Tailscale](https://tailscale.com) on both devices

## Build

```bash
brew install opencode xcodegen
```

```bash
xcodegen
```

```bash
open Ensemble.xcodeproj
```

To make the installer (`dist/Ensemble-<version>.dmg`, which holds the Install Ensemble app, and `dist/SHA256SUMS`) from the last commit:

```bash
scripts/make-installer.sh
```

## How it works

See [docs/DESIGN.md](docs/DESIGN.md).

## Contributors

- Luke Garito ([@coquetteluke](https://github.com/coquetteluke))
- Claude (Anthropic) (main)
- Gemini (Google) (Secondary)
- ChatGPT (OpenAI), through the [ChatGPT Codex connector](https://github.com/apps/chatgpt-codex-connector) (tbh i never use this; i got a month free which is the only reason why it's up here)

## License

MIT. See [LICENSE](LICENSE).
