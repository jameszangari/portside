# Privacy and permissions

The full list of what Portside sends, asks for, writes and reads. The [README](../README.md#privacy) has the short version.

Portside has no telemetry and no account. Everything stays on your Mac except the requests below.

## Network

Only these hosts:

| Host | When | What is sent |
| --- | --- | --- |
| `api.github.com`, `github.com`, `*.githubusercontent.com` | At launch and daily when automatic checks are on, Check for Updates, Install Update | A version check and the release DMG download. No identifiers. |
| `api.open-meteo.com`, `geocoding-api.open-meteo.com` | Weather widget on | The city you type, then its coordinates |
| `api.anthropic.com` | AI Usage widget with Claude, after you allow it | Claude Code's sign-in token, to ask for your usage |
| `api.github.com` | AI Usage widget with Copilot, after you allow it | The GitHub CLI's token, to ask for your Copilot quota. The optional Copilot CLI source is off by default. |
| Spotify's artwork host (`https` only) | Now Playing with Spotify | A cover art request for the current track |
| The T3 Code computers you add (`https` only) | After you paste a pairing link in Settings > Widgets, while Agents or Top Notch is on | A sign-in that can only read threads. The server sends its thread list; Portside keeps each thread's state, agent, time and project folder in memory and drops the rest. |
| `www.ecb.europa.eu` | Currency Rates on (off by default), when Command Center opens and the rates are over 12 hours old | A request for the day's rate table. Never the amount or currencies you type. |

## Permissions

macOS asks when a feature first needs them.

- **Accessibility:** fit maximized windows clear of the dock; raise an agent's window; read and press items in the native Dock's tile menu; list and focus windows in the App Switcher; list, open and move menu bar items; take the volume and brightness keys for the Top Notch indicator. Restricted mode keeps the sensitive tools off.
- **Notifications:** available update alerts. If declined, the menu bar still marks an available update.
- **Full Disk Access:** optional, granted manually through General > Permissions for protected files such as Trash. It does not override corporate security policy.
- **System Audio Recording:** optional actual-playback measurement. Audio buffers are reduced to levels locally and discarded, never saved or sent. Full Disk Access does not grant this permission.
- **Screen Recording:** optional window previews in the App Switcher, captured with ScreenCaptureKit only while the switcher is open, kept in memory, never saved or sent.
- **Bluetooth:** optional Live AirPods levels (Top Notch, off by default). Portside listens for the battery levels AirPods broadcast nearby, only while a pair is connected. Off in restricted mode.
- **Calendar:** the Calendar widget's next event and the Top Notch meeting countdown (off in restricted mode), and Command Center's My Schedule, which reads today's and tomorrow's events when the panel opens.
- **Automation:** Finder (empty Trash, Trash count), System Events (Open at Login, dark mode), Spotify or Music (Now Playing; other players need no permission), Terminal or iTerm (bring an agent's tab forward). The Shortcuts tool runs `/usr/bin/shortcuts` only when you pick a shortcut.
- **Keychain:** Clipboard History keeps its encryption key in your login keychain (`com.james.portside.clipboard-history`, this Mac only, available while unlocked). The sign-in for each T3 Code computer you add is there too (`com.james.portside.t3-servers`) until you remove it in Settings; to end it on the other side, use Authorized clients in that T3 Code.
- **Files and folders:** only the folders you add to Command Center file search, and files you drop on the Top Notch.

## Files Portside writes

- `~/Library/Application Support/com.james.portside/`: `dock.json` and its backups, `native-dock-backup.json` while the macOS Dock is hidden, plus `agent-hook.sh` and `agents/` if you install the agent hooks. Optional tools add their own files there, each only once used: Command Center history, snippets and searchable folders, favorites and shortcuts, and the scripts folder (`command-center-*.json`), the last currency rates (`currency-rates.json`), encrypted clipboard history (`command-center-clipboard.bin` and the `command-center-clipboard.images` folder, kept for the time you choose and cleared by Clear History), the Top Notch file list (`notch-shelf-files.json`, paths only, not copies), a chosen menu bar icon, and menu bar backups and a crash journal.
- `~/Library/Logs/Portside/update.log`.
- Only if you click Install Hooks: entries in `~/.claude/settings.json`, `~/.codex/hooks.json` and `~/.codex/config.toml`, each backed up once to `<file>.portside.bak`. Remove Hooks undoes it.
- With "Hide the macOS Dock" on: `autohide` and `autohide-delay` in `com.apple.dock`, restored on quit.
- Menu bar hiding on macOS 27 (experimental), only after you grant each file in Settings and with a backup first: the saved item order in `com.apple.MenuBar.plist` (then `MenuBarAgent` restarts to read it), and the per-app menu bar list in Control Center's settings (Native method). The Live Activities switch writes only `RemoteLiveActivitiesEnabled` in `com.apple.controlcenter`, when you flip it, backed up first.

## What widgets read

AI Usage reads Claude Code's keychain token only after you agree, Codex's local session logs in `~/.codex/sessions`, and, only after you agree, your Copilot quota using `gh auth token`, or the Copilot CLI if separately enabled. Agents reads the hook files above, the T3 Code, OpenCode and Bionic (`~/.lmstudio/apps/bionic/projects/*/.internal/ng-sessions.sqlite`) session databases read-only, the command line, start time and working folder of running `claude` and `codex` processes (to spot one-shot runs inside other apps; nothing is kept on disk), and, with Accessibility, whether a ChatGPT app window's composer shows Stop (a reply in progress) and its title. Battery, System Stats, CPU and Memory read local system counters. Now Playing asks Spotify or Music what is playing, and reads the system's Now Playing for other players through a bundled helper run by the system's `perl`. The Top Notch reads AirPods battery levels with `system_profiler`. The music visualizer, when React to the sound is on, taps only the playing app's audio for its levels and keeps nothing. Clipboard History (off by default) skips passwords and other sensitive pasteboard types and apps you exclude.

## Command Center tools

Each is optional and off by default.

- **Clipboard History** keeps the text you copy for the time you choose, a day by default, encrypted with a key in your keychain, and never syncs or sends it. It skips what apps mark as secret, copies made while a password field has the keyboard, built-in password managers and the apps you skip. It cannot recognize every secret. Turning it off drops it from memory; the encrypted file stays until it expires or you clear it. "Keep images and files too" is a separate choice, off by default: images are encrypted the same way, one file each, and only the paths of copied files are kept. A pinned entry stays until you unpin, delete or clear it.
- **Files** reads the names of files and folders inside the folders you add, never their contents, and does not follow symbolic links. The index lives in memory and is dropped when you remove the folder or turn Files off.
- **Shortcuts** runs only the Apple Shortcut you pick, with no input, through macOS's own `shortcuts` tool. A search never runs one.
- **Snippets, quicklinks, favorites, aliases, shortcuts and learned order** stay on this Mac. Learned order keeps which result you opened, how often and when, never what you typed.
- **Snippet Keywords** listens to typing in other apps to spot a keyword. It keeps at most the last 31 characters, in memory only, and forgets them on a click, an app switch, a shortcut or a password field. Nothing typed is written, logged or sent. Putting the text in uses the pasteboard for a moment and then puts back what was there.
- **Script Commands** runs only the script you pick, from the one folder you chose. A script can do anything you can, so only add ones you trust.
- **Open Windows and App Menus** read window titles and menu names through Accessibility while the panel is open and keep them in memory only.
- **Agents and music** show what the Agents and Now Playing widgets already read, including thread titles, only while the panel is open. Titles are not saved or logged. `t3` followed by text hands that text to T3 Code on this Mac when you press Return.
- **Web search** opens your browser with what you typed, only when you pick that row.
- **Local AI** uses an on-device model for port questions only. It has no cloud fallback, downloads no model and starts no runtime.

## Local Servers

Optional, off by default. when you search a port or server in Command Center, or pick Refresh, Portside runs `/usr/sbin/lsof` once to list the TCP servers your account runs and reads each one's start time, owner and executable path from macOS. It also reads each one's working directory and names the project from the nearest Git repository above it (shown as inferred, or Unknown). It never reads their arguments or environment, never connects to them, and keeps the list only while the panel is open. While server results are showing, a listener that exits disappears right away (a macOS process-exit event, confirmed before removal) and a background re-list finds new ones every few seconds, backing off when nothing changes and stopping after a few quiet rounds; nothing runs when the panel is closed, the query shows no servers, or the module is off. Stop Server requires your confirmation of the process, PID and port, rechecks ownership and identity, and sends only SIGTERM; protected, unknown and changed targets are refused. Only its still-running receipt unlocks a separate Force Stop (SIGKILL) confirmation, defaulting to Cancel and warning about data loss. Force Stop revalidates the exact process and listener again, sends once, then refreshes all server results. No automatic escalation or retry exists. With Local AI on, a port question you type is read by Apple's on-device model on this Mac (never a hosted service); the model only names the port, and nothing it writes is run or shown.
