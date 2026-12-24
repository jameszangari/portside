import AppKit
import Carbon

/// What the system commands do, injected so tests never sleep the Mac or
/// quit an app. Each returns nil on success, else why not.
struct SystemActions {
    var lock: @MainActor () -> String?
    /// `/usr/bin/pmset` with one fixed argument.
    var power: @MainActor (_ argument: String) async -> String?
    /// Asks loginwindow; macOS shows its own dialog for these.
    var session: @MainActor (_ request: SessionRequest) -> String?
    var screenSaver: @MainActor () async -> String?
    var emptyTrash: @MainActor () async -> String?
    var openTrash: @MainActor () -> Void
    var toggleAppearance: @MainActor () async -> String?
    var volume: @MainActor () -> Float?
    var setVolume: @MainActor (Float) -> Bool
    var isMuted: @MainActor () -> Bool
    var setMuted: @MainActor (Bool) -> Bool
    var ejectable: @MainActor () -> [URL]
    var eject: @MainActor (URL) -> String?
    /// Regular apps other than Finder and Portside.
    var apps: @MainActor () -> [NSRunningApplication]
    var pickColor: @MainActor (@escaping @MainActor (String?) -> Void) -> Void

    enum SessionRequest: Equatable {
        case logOut, restart, shutDown

        /// The events that open macOS's own "Are you sure" dialog.
        var eventID: AEEventID {
            switch self {
            case .logOut: return AEEventID(kAELogOut)
            case .restart: return AEEventID(kAEShowRestartDialog)
            case .shutDown: return AEEventID(kAEShowShutdownDialog)
            }
        }
    }

    static var live: SystemActions {
        SystemActions(
            lock: { LockScreen.now() ? nil : "macOS would not lock the screen. Use Control-Command-Q." },
            power: { argument in
                let run = await LsofRunner.run(
                    LsofInvocation(executableURL: URL(fileURLWithPath: "/usr/bin/pmset"), arguments: [argument], environment: ["LC_ALL": "C"]),
                    limits: LsofLimits(deadline: .seconds(5), stdoutCap: 4096, stderrCap: 4096)
                )
                return run.termination == .exited(0) ? nil : "macOS would not do that now."
            },
            session: { request in
                let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.loginwindow")
                let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: request.eventID, targetDescriptor: target,
                                                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                do {
                    _ = try event.sendEvent(options: [.noReply], timeout: 5)
                    return nil
                } catch {
                    return "macOS did not take the request. Use the Apple menu."
                }
            },
            screenSaver: {
                let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
                do {
                    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    return nil
                } catch {
                    return "The screen saver did not start."
                }
            },
            emptyTrash: { await script("tell application \"Finder\" to empty the trash", app: "Finder") },
            openTrash: { _ = NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")) },
            toggleAppearance: {
                await script("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode", app: "System Events")
            },
            volume: { SystemVolumeObserver.defaultDevice().flatMap(SystemVolumeObserver.level)?.volume },
            setVolume: SystemVolumeObserver.setVolume,
            isMuted: { SystemVolumeObserver.defaultDevice().flatMap(SystemVolumeObserver.level)?.muted ?? false },
            setMuted: SystemVolumeObserver.setMuted,
            ejectable: {
                let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]
                return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []).filter { url in
                    guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return false }
                    return values.volumeIsEjectable == true || values.volumeIsRemovable == true
                }
            },
            eject: { url in
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                    return nil
                } catch {
                    return "\(url.lastPathComponent) is still in use."
                }
            },
            apps: {
                NSWorkspace.shared.runningApplications.filter {
                    $0.activationPolicy == .regular && !$0.isTerminated && $0.bundleIdentifier != "com.apple.finder"
                        && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                }
            },
            pickColor: { done in
                NSColorSampler().show { color in
                    let hex = color.flatMap(ColorText.hex)
                    MainActor.assumeIsolated { done(hex) }
                }
            }
        )
    }

    /// A fixed AppleScript, off the main thread (the first one asks for
    /// Automation permission and waits for the answer).
    private static func script(_ source: String, app: String) async -> String? {
        await Task.detached(priority: .userInitiated) {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            guard let error else { return nil }
            return (error[NSAppleScript.errorNumber] as? Int) == Int(errAEEventNotPermitted)
                ? "Allow \(app) for Portside in System Settings > Privacy & Security > Automation."
                : "\(app) did not finish."
        }.value
    }
}

/// `#RRGGBB` reading and writing, for picked and copied colors.
enum ColorText {
    static func hex(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }

    /// `#abc`, `#aabbcc` or `#aabbccdd` (the alpha is ignored), nothing else.
    static func parse(_ text: String) -> NSColor? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#"), trimmed.count <= 9 else { return nil }
        var digits = String(trimmed.dropFirst())
        guard digits.allSatisfy(\.isHexDigit), [3, 6, 8].contains(digits.count) else { return nil }
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard let value = UInt32(digits.prefix(6), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

/// Mac-wide commands: lock, sleep, volume, Trash, appearance, quitting apps.
/// They belong to the Command Center module, so they come and go with it.
@MainActor
enum SystemCommands {
    static let setVolume = CommandID("commandCenter.setVolume")!
    static let quitApp = CommandID("commandCenter.quitApp")!
    static let forceQuitApp = CommandID("commandCenter.forceQuitApp")!
    static let hideApp = CommandID("commandCenter.hideApp")!
    static let restartApp = CommandID("commandCenter.restartApp")!
    static let revealApp = CommandID("commandCenter.revealApp")!
    static let quitAll = CommandID("commandCenter.quitAllApps")!
    static let emptyTrash = CommandID("commandCenter.emptyTrash")!
    private static let group = "System"

    static func commands(_ actions: SystemActions) -> [CommandDescriptor] {
        func outcome(_ problem: String?, _ message: String? = nil) -> Result<String?, CommandFailure> {
            problem.map { .failure(CommandFailure(reason: $0)) } ?? .success(message)
        }
        func plain(_ name: String, _ title: String, _ keywords: [String], _ symbol: String, confirmation: @escaping () -> String? = { nil },
                   unavailable: @escaping () -> String? = { nil }, run: @escaping @MainActor () async -> Result<String?, CommandFailure>) -> CommandDescriptor {
            CommandDescriptor(id: CommandID("commandCenter.\(name)")!, title: title, keywords: keywords, symbolName: symbol, group: group,
                              confirmation: confirmation, unavailableReason: unavailable) { _ in await run() }
        }
        func step(_ change: Float) -> Result<String?, CommandFailure> {
            guard let now = actions.volume(), actions.setVolume(now + change) else { return outcome("This output has no volume control.") }
            return .success("Volume \(Int((min(1, max(0, now + change)) * 100).rounded()))%")
        }
        func app(_ input: CommandInput) -> NSRunningApplication? {
            guard case .integer(let pid) = input else { return nil }
            return actions.apps().first { $0.processIdentifier == pid_t(pid) }
        }
        let gone = CommandFailure(reason: "That app has already quit.")
        let pid = CommandInputSchema.integer(1...Int(Int32.max))

        return [
            plain("lockScreen", "Lock Screen", ["lock", "secure"], "lock",
                  unavailable: { LockScreen.isAvailable ? nil : "This version of macOS does not offer it. Use Control-Command-Q." }) { outcome(actions.lock()) },
            plain("sleep", "Sleep", ["suspend"], "moon.zzz") { outcome(await actions.power("sleepnow")) },
            plain("sleepDisplays", "Sleep Displays", ["screen", "monitor", "off"], "display") { outcome(await actions.power("displaysleepnow")) },
            plain("screenSaver", "Start Screen Saver", ["screensaver"], "sparkles.tv") { outcome(await actions.screenSaver()) },
            plain("logOut", "Log Out", ["sign out"], "rectangle.portrait.and.arrow.right") { outcome(actions.session(.logOut)) },
            plain("restart", "Restart", ["reboot"], "arrow.clockwise.circle") { outcome(actions.session(.restart)) },
            plain("shutDown", "Shut Down", ["power off", "turn off"], "power") { outcome(actions.session(.shutDown)) },
            plain("toggleAppearance", "Toggle Dark Mode", ["light", "appearance", "theme"], "circle.lefthalf.filled") { outcome(await actions.toggleAppearance()) },
            plain("volumeUp", "Volume Up", ["louder", "sound"], "speaker.wave.3") { step(0.0625) },
            plain("volumeDown", "Volume Down", ["quieter", "sound"], "speaker.wave.1") { step(-0.0625) },
            plain("toggleMute", "Toggle Mute", ["unmute", "silence", "sound", "volume"], "speaker.slash") {
                let muted = !actions.isMuted()
                return actions.setMuted(muted) ? .success(muted ? "Muted" : "Sound on") : outcome("This output cannot be muted.")
            },
            plain("openTrash", "Open Trash", ["bin"], "trash") {
                actions.openTrash()
                return .success(nil)
            },
            plain("emptyTrash", "Empty Trash", ["bin", "delete"], "trash.slash", confirmation: { "Erase everything in the Trash for good?" }) {
                outcome(await actions.emptyTrash(), "Trash emptied")
            },
            plain("ejectDisks", "Eject All Disks", ["unmount", "usb", "drive"], "eject") {
                let disks = actions.ejectable()
                guard !disks.isEmpty else { return outcome("There is nothing to eject.") }
                let problems = disks.compactMap(actions.eject)
                return outcome(problems.first, disks.count == 1 ? "Ejected \(disks[0].lastPathComponent)" : "Ejected \(disks.count) disks")
            },
            plain("hideAllApps", "Hide All Apps", ["show desktop", "minimize"], "macwindow.badge.minus") {
                actions.apps().forEach { $0.hide() }
                return .success(nil)
            },
            plain("hideOtherApps", "Hide Other Apps", ["focus", "distraction"], "macwindow.on.rectangle") {
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                actions.apps().filter { $0.processIdentifier != front }.forEach { $0.hide() }
                return .success(nil)
            },
            plain("quitAllApps", "Quit All Apps", ["close"], "xmark.square", confirmation: {
                let count = actions.apps().count
                return count == 0 ? nil : count == 1 ? "Quit the app that is open?" : "Quit all \(count) open apps?"
            }) {
                let apps = actions.apps()
                guard !apps.isEmpty else { return outcome("No apps are open.") }
                apps.forEach { $0.terminate() }
                return .success(nil)
            },
            plain("pickColor", "Pick Color", ["eyedropper", "hex", "sampler"], "eyedropper") {
                // After the panel is gone, so it is never what gets sampled.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    MainActor.assumeIsolated {
                        actions.pickColor { hex in
                            guard let hex else { return }
                            CommandCenterStatus.shared.copyPicked?(hex)
                        }
                    }
                }
                return .success(nil)
            },
            CommandDescriptor(id: setVolume, title: "Set Volume", keywords: ["sound"], symbolName: "speaker.wave.2", input: .string(maxLength: 40), group: group) { input in
                guard case .string(let raw) = input, let text = CommandCenterArgument.split(raw).text,
                      let value = Int(text.trimmingCharacters(in: CharacterSet(charactersIn: "% "))), (0...100).contains(value) else {
                    return outcome("Type a number from 0 to 100.")
                }
                return actions.setVolume(Float(value) / 100) ? .success("Volume \(value)%") : outcome("This output has no volume control.")
            },
            CommandDescriptor(id: quitApp, title: "Quit App", symbolName: "xmark.circle", input: pid, group: group) { input in
                guard let app = app(input) else { return .failure(gone) }
                return app.terminate() ? .success(nil) : outcome("\(app.localizedName ?? "The app") would not quit.")
            },
            CommandDescriptor(id: forceQuitApp, title: "Force Quit App", symbolName: "xmark.octagon", input: pid, group: group) { input in
                guard let app = app(input) else { return .failure(gone) }
                return app.forceTerminate() ? .success(nil) : outcome("macOS would not stop \(app.localizedName ?? "the app").")
            },
            CommandDescriptor(id: hideApp, title: "Hide App", symbolName: "eye.slash", input: pid, group: group) { input in
                guard let app = app(input) else { return .failure(gone) }
                app.hide()
                return .success(nil)
            },
            CommandDescriptor(id: restartApp, title: "Restart App", symbolName: "arrow.clockwise", input: pid, group: group) { input in
                guard let app = app(input), let url = AppLauncher.launchURL(for: app) else { return .failure(gone) }
                let name = app.localizedName ?? "The app"
                guard app.terminate() else { return outcome("\(name) would not quit.") }
                // It may ask about unsaved work; wait a little, then leave it be.
                for _ in 0..<50 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(100)) }
                guard app.isTerminated else { return outcome("\(name) is still open. It may be asking about unsaved work.") }
                do {
                    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    return .success(nil)
                } catch {
                    return outcome("\(name) did not open again.")
                }
            },
            CommandDescriptor(id: revealApp, title: "Show App in Finder", symbolName: "folder", input: .string(maxLength: 4096), group: group) { input in
                guard case .string(let path) = input, path.hasPrefix("/"), path.hasSuffix(".app"), FileManager.default.fileExists(atPath: path) else {
                    return outcome("That app is no longer there.")
                }
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                return .success(nil)
            },
        ]
    }

    /// Set Volume takes a number, so it gets a row of its own.
    static func volumeItem(_ registry: CommandRegistry) -> CommandCenterItem {
        var item = CommandCenterItem(
            id: .tool("setVolume"), kind: .command, title: "Set Volume", subtitle: group, symbolName: "speaker.wave.2", keywords: ["sound", "level"],
            unavailableReason: registry.reason(setVolume), invocation: CommandInvocation(command: setVolume, input: .string("volume")),
            primaryTitle: "Set Volume", copyValue: "tool:setVolume", copyTitle: "Copy Result ID"
        )
        item.argument = CommandCenterArgument(title: "Set Volume to {text}", prompt: "Type a number from 0 to 100.", names: ["volume"])
        return item
    }

    /// The Action Panel rows of a running app.
    static func appActions(pid: pid_t, name: String) -> [CommandCenterItemAction] {
        let input = CommandInput.integer(Int(pid))
        return [
            CommandCenterItemAction(title: "Quit \(name)", symbolName: "xmark.circle", invocation: CommandInvocation(command: quitApp, input: input), shortcut: "⌘⇧Q"),
            CommandCenterItemAction(title: "Restart \(name)", symbolName: "arrow.clockwise", invocation: CommandInvocation(command: restartApp, input: input)),
            CommandCenterItemAction(title: "Hide \(name)", symbolName: "eye.slash", invocation: CommandInvocation(command: hideApp, input: input)),
            CommandCenterItemAction(title: "Force Quit \(name)", symbolName: "xmark.octagon", invocation: CommandInvocation(
                command: forceQuitApp, input: input, confirmation: "Force quit \(name)? Unsaved work in it is lost."
            )),
        ]
    }
}

/// macOS System Settings panes, opened by Apple's own links.
enum SystemPanes {
    static let list: [(id: String, title: String, symbol: String, keywords: [String])] = [
        ("com.apple.wifi-settings-extension", "Wi-Fi", "wifi", ["network", "internet"]),
        ("com.apple.BluetoothSettings", "Bluetooth", "wave.3.right", ["airpods", "headphones"]),
        ("com.apple.Network-Settings.extension", "Network", "network", ["ethernet", "vpn", "dns"]),
        ("com.apple.Battery-Settings.extension", "Battery", "battery.100", ["power", "energy"]),
        ("com.apple.systempreferences.GeneralSettings", "General", "gear", ["about"]),
        ("com.apple.Software-Update-Settings.extension", "Software Update", "arrow.down.circle", ["macos", "upgrade"]),
        ("com.apple.settings.Storage", "Storage", "internaldrive", ["disk", "space"]),
        ("com.apple.LoginItems-Settings.extension", "Login Items", "list.bullet.rectangle", ["startup", "open at login"]),
        ("com.apple.Accessibility-Settings.extension", "Accessibility", "accessibility", ["voiceover", "zoom"]),
        ("com.apple.Appearance-Settings.extension", "Appearance", "circle.lefthalf.filled", ["dark", "light", "accent"]),
        ("com.apple.ControlCenter-Settings.extension", "Control Center", "switch.2", ["menu bar"]),
        ("com.apple.Desktop-Settings.extension", "Desktop and Dock", "dock.rectangle", ["stage manager", "hot corners"]),
        ("com.apple.Displays-Settings.extension", "Displays", "display", ["resolution", "monitor", "night shift"]),
        ("com.apple.Wallpaper-Settings.extension", "Wallpaper", "photo", ["background", "desktop picture"]),
        ("com.apple.Notifications-Settings.extension", "Notifications", "bell", ["alerts"]),
        ("com.apple.Sound-Settings.extension", "Sound", "speaker.wave.2", ["audio", "output", "input", "microphone"]),
        ("com.apple.Focus-Settings.extension", "Focus", "moon", ["do not disturb"]),
        ("com.apple.Screen-Time-Settings.extension", "Screen Time", "hourglass", ["limits"]),
        ("com.apple.Lock-Screen-Settings.extension", "Lock Screen Settings", "lock", ["password", "sleep"]),
        ("com.apple.settings.PrivacySecurity.extension", "Privacy and Security", "hand.raised", ["permissions", "filevault", "firewall"]),
        ("com.apple.Touch-ID-Settings.extension", "Touch ID and Password", "touchid", ["fingerprint"]),
        ("com.apple.Users-Groups-Settings.extension", "Users and Groups", "person.2", ["accounts"]),
        ("com.apple.AirDrop-Handoff-Settings.extension", "AirDrop and Handoff", "airplayaudio", ["continuity"]),
        ("com.apple.Sharing-Settings.extension", "Sharing", "person.wave.2", ["remote login", "file sharing", "ssh"]),
        ("com.apple.Siri-Settings.extension", "Siri", "waveform", ["apple intelligence", "assistant"]),
        ("com.apple.Spotlight-Settings.extension", "Spotlight", "magnifyingglass", ["search"]),
        ("com.apple.Date-Time-Settings.extension", "Date and Time", "clock", ["time zone"]),
        ("com.apple.Localization-Settings.extension", "Language and Region", "globe", ["translation"]),
        ("com.apple.Time-Machine-Settings.extension", "Time Machine", "clock.arrow.circlepath", ["backup"]),
        ("com.apple.SystemProfiler.AboutExtension", "About This Mac", "info.circle", ["version", "serial"]),
        ("com.apple.Internet-Accounts-Settings.extension", "Internet Accounts", "at", ["mail", "calendar"]),
        ("com.apple.Keyboard-Settings.extension", "Keyboard", "keyboard", ["shortcuts", "input", "dictation"]),
        ("com.apple.Mouse-Settings.extension", "Mouse", "computermouse", ["pointer", "scroll"]),
        ("com.apple.Trackpad-Settings.extension", "Trackpad", "rectangle.and.hand.point.up.left", ["gestures"]),
        ("com.apple.Print-Scan-Settings.extension", "Printers and Scanners", "printer", ["print"]),
    ]

    @MainActor static let openCommand = CommandID("commandCenter.openSystemPane")!

    static func url(_ id: String) -> URL? {
        guard list.contains(where: { $0.id == id }) else { return nil }
        return URL(string: "x-apple.systempreferences:\(id)")
    }

    @MainActor static func items(_ registry: CommandRegistry) -> [CommandCenterItem] {
        let reason = registry.reason(openCommand)
        return list.map { pane in
            CommandCenterItem(
                id: .systemPane(pane.id), kind: .systemPane, title: pane.title, subtitle: "macOS Settings", symbolName: pane.symbol,
                keywords: ["system settings", "macos"] + pane.keywords, unavailableReason: reason,
                invocation: CommandInvocation(command: openCommand, input: .string(pane.id)),
                primaryTitle: "Open in System Settings", copyValue: pane.id, copyTitle: "Copy Pane ID"
            )
        }
    }
}
