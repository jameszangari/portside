# Contributing to Portside

Thanks for helping. Portside is a native macOS dock replacement written in Swift (SwiftUI and AppKit).

## Build

SwiftPM only. Do not add an Xcode project.

```
source scripts/swift-env.sh   # faster cold debug builds on Xcode 26/27
swift build
swift run portside
CFFIXED_USER_HOME=/tmp/portside-tests swift test
CFFIXED_USER_HOME=/tmp/portside-tests swift test --parallel   # same tests, about half the time
```

You need macOS 26 or later on Apple Silicon and the Xcode command line tools. Do not run two SwiftPM commands in the repo at once; they share one `.build` lock.

GitHub does not build or test pull requests. Before a merge, run the tests above and a release build (`scripts/build-app.sh`) yourself. For a check on clean machines, for example before a release, start `.github/workflows/build.yml` by hand (Actions > Build and test > Run workflow, or `gh workflow run build.yml --ref <branch>`). It runs on GitHub's `xcode-27` runner (macOS 27, newest Xcode 27 on the image). Two jobs run side by side: `test` (debug build, then `swift test --parallel` with an isolated home) and `build` (`scripts/build-app.sh`, whose release build makes an ad hoc signed `build/Portside.app`, then `scripts/smoke-launch.sh`, which starts that app with a throwaway home on the left edge, checks it is still running after 10 s and quits cleanly, and checks `com.apple.dock` was not changed). The zipped app is kept as a run artifact for 7 days. When `build` finishes, a third job launches that same app on GitHub's `macos-26` runner, because Portside supports macOS 26 and 27 but builds only with the Xcode 27 SDK; it catches a macOS 27 API used without an `#available` check. A release build catches shipping code that calls a debug-only symbol. Run `scripts/smoke-launch.sh` yourself after `scripts/build-app.sh`; it shows a dock on the left edge for 10 s.

In tests, wait for a change that should happen with `waitUntil` (`Tests/portsideTests/TestWait.swift`), not a fixed sleep: a fixed sleep races on a slower machine. A fixed sleep is fine only to show that something did not happen.

To build a `.app` without the maintainer's signing identity, sign ad hoc:

```
SIGN_IDENTITY=- scripts/build-app.sh
open build/Portside.app
```

Ad hoc builds make macOS ask for permissions again whenever the binary changes. The scripts `setup-signing.sh`, `setup-notary.sh`, `release.sh`, `publish-release.sh` and `make-dmg.sh` are for the maintainer's releases; you do not need them. Full details are in [docs/BUILD.md](docs/BUILD.md).

## Ground rules

- **Responsiveness is the point.** No polling timers in the reveal and hide path (allowed: one cancelable hide-delay timer, widget refresh, running-app cache refresh). Reveal should start within about a frame of the cursor touching the edge, and the first click must work without stealing focus.
- **Public APIs by default.** A private API needs its own file, `dlopen`/`dlsym` with a graceful fallback so an OS update degrades instead of crashing, and a note in the Notes section of [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
- **Do not change `com.apple.dock` settings** except through the existing hide-the-Dock feature, which saves the prior values and restores them.
- **Match the surrounding code:** naming, comment density, idiom. Keep comments short and plain.
- **Verify, do not assume.** Run `swift build` and read the output, `CFFIXED_USER_HOME=/tmp/portside-tests swift test` for settings and other covered contracts, and `swift run` to catch launch crashes (it quits a running Portside first and reopens it afterward; `PORTSIDE_ALLOW_SECOND_COPY=1` keeps both). Hover and click behavior needs a person; say in the PR what you tried by hand.

## Pull requests

- Fork, branch from `main`, and open a PR. `main` is protected; nothing is pushed to it directly.
- Keep a PR to one change. Describe what changed and how you tested it.
- Update the docs your change touches: `README.md` (Features table, cards, Planned and Privacy; see [docs/agents/readme.md](docs/agents/readme.md)), `docs/PRIVACY.md` (new hosts, permissions or files), `docs/FEATURES.md`, `docs/ARCHITECTURE.md` (layout tree for new files), `docs/DATA.md` (new `dock.json` keys), `docs/CHECKLIST.md`. List a feature only when it is built and working.
- Report security problems privately, see [SECURITY.md](SECURITY.md).

By contributing you agree your work is released under the [MIT License](LICENSE).
