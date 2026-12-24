import SwiftUI

struct AgentNotchSettingsView: View {
    @ObservedObject var model: DockModel
    /// Shows the Clipboard History settings, which the Clipboard page needs.
    var openClipboardSettings: () -> Void = {}
    /// Form's DisclosureGroup often fails to collapse; match Appearance's
    /// chevron row that toggles the editor under it.
    @State private var accentOpen = false
    /// The one open section; the preview shows the part it changes.
    @State private var openSection: String?
    private var scene: NotchPreviewScene { openSection.flatMap { Self.scenes[$0] } ?? .strip }
    @State private var confirmReset = false
    @ObservedObject private var accessibility = AccessibilityTrust.shared
    @ObservedObject private var hotkeyStatus = NotchShelfHotkeyStatus.shared

    private var preferences: AgentNotchSettings { model.agentNotchSettings }

    var body: some View {
        // The preview stays in view while the sections scroll under it.
        VStack(spacing: 0) {
            // Off, it shows the open shelf, so you can see what you would get.
            NotchSettingsPreview(preferences: preferences, scene: model.showAgentNotch ? scene : .page(.widgets))
                .padding(.horizontal, 20).padding(.top, 14)
            Divider()
            Form {
                Section {
                    Toggle(isOn: Binding(get: { model.showAgentNotch }, set: { model.setShowAgentNotch($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Top Notch")
                            Text("Shows your music, agents and alerts beside the notch. Point at the notch to open the shelf\(model.showAgentNotch ? "." : ", as above.")").helperStyle()
                        }
                    }
                    .settingsAnchor("Top Notch")
                }
                if model.showAgentNotch { details }
            }
        }
    }

    /// What each section's preview shows: the part of the notch it changes.
    private static let scenes: [String: NotchPreviewScene] = [
        "Strip": .strip,
        "Shelf": .page(.widgets),
        "Alerts": .card(.airPods),
        "Music": .card(.music),
        "Agents": .page(.agents),
        "Files": .page(.files),
        "Keyboard shortcuts": .strip,
        "Volume and brightness": .volume,
        "Look and feel": .card(.music),
        "Displays": .strip,
    ]

    /// One section open at a time; opening one closes the other.
    private func folded(_ title: String) -> Binding<Bool> {
        Binding(get: { openSection == title }, set: { open in
            if open { openSection = title } else if openSection == title { openSection = nil }
        })
    }

    /// Everything past the on switch, shown while Top Notch is on (SHELF-12):
    /// one section per part of the notch, nothing hidden by another switch
    /// except a setting's own details.
    @ViewBuilder
    private var details: some View {
        Section {
            SettingsFold("Strip", symbol: "capsule", summary: stripSummary, isOpen: folded("Strip")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What shows beside the notch, most important first")
                    Text("There is room for two at a time, one on each side.").helperStyle()
                    ForEach(Array(preferences.stripOrder.enumerated()), id: \.element) { index, activity in
                        HStack(spacing: 8) {
                            Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary).frame(width: 18, alignment: .trailing)
                            Text(activity.title)
                            Spacer()
                            Button { model.updateAgentNotch { $0.stripOrder.swapAt(index, index - 1) } } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.borderless).disabled(index == 0).accessibilityLabel("Move \(activity.title) up")
                            Button { model.updateAgentNotch { $0.stripOrder.swapAt(index, index + 1) } } label: { Image(systemName: "chevron.down") }
                                .buttonStyle(.borderless).disabled(index == preferences.stripOrder.count - 1)
                                .accessibilityLabel("Move \(activity.title) down")
                        }
                    }
                }
                slider("Width", \.compactWidth, AgentNotchSettings.compactWidthRange, unit: "pt")
            }
            SettingsFold("Shelf", symbol: "rectangle.topthird.inset.filled", summary: shelfSummary, isOpen: folded("Shelf")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Pages inside the open shelf")
                    ForEach(Array(preferences.shelfPages.order.enumerated()), id: \.element) { index, page in
                        shelfPageRow(page, index: index)
                    }
                }
                Picker("Page it opens on", selection: binding(\.shelfPages.start)) {
                    ForEach(NotchShelfStartPage.allCases) { Text($0.title).tag($0) }
                }
                Picker("Left side of the Widgets page", selection: binding(\.shelfLeadingWidget)) {
                    ForEach(NotchShelfSlot.allCases) { Text($0.title).tag($0) }
                }
                Picker("Right side of the Widgets page", selection: binding(\.shelfTrailingWidget)) {
                    ForEach(NotchShelfSlot.allCases) { Text($0.title).tag($0) }
                }
                Picker("Agent card shows", selection: binding(\.agentCard)) {
                    ForEach(NotchAgentCard.allCases) { Text($0 == .latest ? "The latest agent" : "All agents").tag($0) }
                }
                .pickerStyle(.segmented)
            }
            SettingsFold("Alerts", symbol: "bell.badge", summary: alertsSummary, isOpen: folded("Alerts")) {
                Text("An alert takes the right side of the notch for 4 seconds.").helperStyle()
                Picker(selection: binding(\.meetingMinutes)) {
                    ForEach(NotchMeetingSoon.choices, id: \.self) { minutes in
                        Text(minutes == 0 ? "Off" : "\(minutes) min before").tag(minutes)
                    }
                } label: {
                    Text("Meeting soon")
                    Text("Reads your calendar. Shows a timer once the meeting starts.").helperStyle()
                }
                .disabled(model.restrictedMode)
                Toggle("Agent finished or needs you", isOn: binding(\.alertAgents))
                Toggle("Battery low or charging", isOn: binding(\.alertBattery))
                if preferences.alertBattery {
                    Picker("Low battery at", selection: binding(\.batteryLowPercent)) {
                        ForEach(AgentNotchSettings.batteryLowChoices, id: \.self) { Text("\($0)%").tag($0) }
                    }
                }
                Toggle("AirPods connected or low", isOn: binding(\.alertAirPods))
                if preferences.alertAirPods {
                    Picker("Low AirPods at", selection: binding(\.airPodsLowPercent)) {
                        ForEach(AgentNotchSettings.batteryLowChoices, id: \.self) { Text("\($0)%").tag($0) }
                    }
                }
                Toggle(isOn: binding(\.airPodsLive)) {
                    Text("Update AirPods levels right away")
                    Text("Listens over Bluetooth, so macOS asks first. Off, levels update every 5 minutes.").helperStyle()
                }
                    .disabled(model.restrictedMode)
                if model.restrictedMode {
                    Text("Off in restricted mode: meetings read your calendar and live AirPods levels scan Bluetooth.").helperStyle()
                } else if preferences.airPodsLive, AirPodsLiveScanner.denied {
                    Text("Bluetooth access is off for Portside. Turn it on in System Settings > Privacy & Security > Bluetooth.").helperStyle()
                }
                Toggle("Rain or snow soon", isOn: binding(\.alertWeather))
            }
            SettingsFold("Music", symbol: "music.note", summary: musicSummary, isOpen: folded("Music")) {
                Toggle("Show music", isOn: binding(\.showMedia))
                if preferences.showMedia {
                    Picker("Style", selection: binding(\.musicStyle)) {
                        ForEach(NotchMusicStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Drag the progress bar to skip ahead or back", isOn: binding(\.musicSeeking))
                    Toggle("Color it like the album cover", isOn: binding(\.musicTint))
                    Toggle("Show the title when a new song starts", isOn: binding(\.musicBanner))
                    Toggle("Hide while paused", isOn: binding(\.musicHideWhenPaused))
                }
            }
            SettingsFold("Agents", symbol: "sparkles", summary: agentsSummary, isOpen: folded("Agents")) {
                Picker("Working animation", selection: binding(\.thinking)) {
                    ForEach(NotchThinkingStyle.allCases) { Text($0.title).tag($0) }
                }
                Text("Which agents to show")
                agentToggle("Claude Code", "claude", \.claude)
                agentToggle("Codex", "codex", \.codex)
                agentToggle("OpenCode", nil, \.opencode)
                agentToggle("Cursor (in T3)", nil, \.cursor)
                agentToggle("Copilot", nil, \.copilot)
                agentToggle("ChatGPT", "chatgpt", \.chatgpt)
                agentToggle("Bionic", "bionic", \.bionic)
                Text("Claude Code and Codex must be connected once, in Settings > Widgets.").helperStyle()
                Picker("Sessions to list", selection: binding(\.filter)) {
                    ForEach(AgentNotchFilter.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Include finished sessions", isOn: binding(\.showFinished))
                if preferences.showFinished {
                    Picker("Hide finished after", selection: binding(\.finishedDismissMinutes)) {
                        ForEach(AgentNotchSettings.finishedDismissChoices, id: \.self) { minutes in
                            Text(minutes == 0 ? "Never" : minutes == 60 ? "1 hour" : "\(minutes) min").tag(minutes)
                        }
                    }
                }
                Stepper("Most sessions to list: \(preferences.maxSessions)", value: binding(\.maxSessions), in: 2...10)
                Text("What to say about each session")
                Toggle("Project name", isOn: binding(\.showProject))
                Toggle("Agent name", isOn: binding(\.showProviderNames))
                Toggle("Terminal or editor it runs in", isOn: binding(\.showHost))
                Toggle("Time since it last did something", isOn: binding(\.showUpdated))
                Toggle("How much of your plan is used", isOn: binding(\.showUsage))
                Toggle("Close the shelf after opening a session", isOn: binding(\.collapseAfterFocus))
            }
            SettingsFold("Files", symbol: "tray", summary: filesSummary, isOpen: folded("Files")) {
                Text("Drag files onto the notch to hold them for later. The files themselves stay where they are.").helperStyle()
                Picker("Keep files for", selection: binding(\.filesKeep)) {
                    ForEach(NotchFilesKeep.allCases) { Text($0.title).tag($0) }
                }
                Toggle(isOn: binding(\.filesRemoveAfterDrag)) {
                    Text("Remove a file after dragging it out")
                    Text("Off, it stays so you can drop it again.").helperStyle()
                }
            }
            SettingsFold("Keyboard shortcuts", symbol: "command", summary: hotkeysSummary, isOpen: folded("Keyboard shortcuts")) {
                shelfHotkey("Open or close the shelf", \.shelfToggleHotkey)
                shelfHotkey("Open on Files", \.shelfFilesHotkey)
                shelfHotkey("Search clipboard", \.shelfClipboardHotkey)
                Picker(selection: binding(\.hotkeyOpenSeconds)) {
                    ForEach(AgentNotchSettings.hotkeyOpenChoices, id: \.self) { seconds in
                        Text(seconds < 60 ? "\(seconds) seconds" : seconds == 60 ? "1 minute" : "\(seconds / 60) minutes").tag(seconds)
                    }
                } label: {
                    Text("Stay open for")
                    Text("After opening with a shortcut. Esc or a click outside closes it sooner.").helperStyle()
                }
            }
            SettingsFold("Volume and brightness", symbol: "speaker.wave.2", summary: levelsSummary, isOpen: folded("Volume and brightness")) {
                Toggle("Show volume changes", isOn: binding(\.hudVolume))
                Toggle(isOn: binding(\.hudBrightness)) {
                    Text("Show brightness changes")
                    Text("For the built-in display, when you change it yourself.").helperStyle()
                }
                Toggle(isOn: binding(\.hudReplaceSystem)) {
                    Text("Hide the macOS one")
                    Text(replaceHelp).helperStyle()
                }
                .disabled(model.restrictedMode || !(preferences.hudVolume || preferences.hudBrightness))
                if preferences.hudReplaceSystem, !accessibility.isTrusted, !model.restrictedMode {
                    Button("Allow Accessibility…") {
                        accessibility.requestAccess(forFeature: "replacing the macOS volume and brightness indicator")
                    }
                }
            }
            SettingsFold("Look and feel", symbol: "paintbrush", summary: lookSummary, isOpen: folded("Look and feel")) {
                slider("Height", \.compactHeight, 24...44, unit: "pt")
                slider("Corner radius", \.cornerRadius, 8...32, unit: "pt")
                slider("Background opacity", \.opacity, 0.75...1, percent: true)
                slider("Card width", \.expandedWidth, 340...560, unit: "pt")
                slider("Text size", \.fontSize, 10...16, unit: "pt")
                slider("Card spacing", \.rowSpacing, 4...16, unit: "pt")
                Toggle("Border", isOn: binding(\.showBorder))
                Toggle("Give each agent its own color", isOn: binding(\.providerColors))
                Button {
                    accentOpen.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Text("Accent color")
                        Spacer()
                        ColorChip(color: preferences.accent.color, size: 18)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(accentOpen ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accentOpen ? "Hide accent color" : "Show accent color")
                if accentOpen {
                    PaletteColorEditor(color: preferences.accent, showsOpacity: false) { color, _ in
                        model.updateAgentNotch { $0.accent = color }
                    }
                }
                slider("Wait before opening", \.shelfHoverDelay, 0...1, milliseconds: true)
                slider("Wait before closing", \.shelfCollapseDelay, 0.1...2, milliseconds: true)
                Toggle("Trackpad tap when it opens", isOn: binding(\.shelfHaptics))
                Toggle("Animate", isOn: binding(\.animate))
                if preferences.animate { slider("Animation time", \.animationDuration, 0.1...0.5, milliseconds: true) }
            }
            SettingsFold("Displays", symbol: "display.2", summary: displaysSummary, isOpen: folded("Displays")) {
                Picker("Show on", selection: binding(\.display)) {
                    ForEach(AgentNotchDisplay.allCases) { Text($0.title).tag($0) }
                }
                Toggle(isOn: binding(\.showInFullScreen)) {
                    Text("Show in full screen")
                    Text("Off hides the notch while an app is full screen.").helperStyle()
                }
            }
        }
        Section {
            Button("Reset Top Notch Settings…") { confirmReset = true }
        }
        .confirmationDialog("Reset every Top Notch setting?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { model.updateAgentNotch { $0 = AgentNotchSettings() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Hotkeys, alerts, tabs and the look go back to their defaults. Files and clipboard history stay.")
        }
    }

    private var stripSummary: String {
        let order = preferences.stripOrder.map { $0 == .meeting ? "meeting" : $0.title.lowercased() }.joined(separator: ", ")
        return "Beside the notch: \(order)"
    }

    private var lookSummary: String {
        "Size, colors, and how fast it opens"
    }

    private var displaysSummary: String {
        preferences.display.title + (preferences.showInFullScreen ? ", also in full screen" : "")
    }

    private var shelfSummary: String {
        "What you see when it opens: \(preferences.shelfLeadingWidget.title) and \(preferences.shelfTrailingWidget.title)"
    }

    private var filesSummary: String {
        let kept = "Kept for \(preferences.filesKeep.title.replacingOccurrences(of: "1 ", with: "a "))"
        return preferences.filesRemoveAfterDrag ? kept + ", removed after dragging out" : kept
    }

    private var levelsSummary: String {
        let shown = settingsList([("Volume", preferences.hudVolume), ("brightness", preferences.hudBrightness)])
        return preferences.hudReplaceSystem && !model.restrictedMode && shown != "Off" ? shown + ", hides the macOS one" : shown
    }

    private var replaceHelp: String {
        if model.restrictedMode { return "Off in restricted mode: it reads the volume and brightness keys." }
        if preferences.hudReplaceSystem && !accessibility.isTrusted { return "Needs Accessibility to handle the volume and brightness keys. Until then macOS shows its own." }
        return "Only the notch shows the level: Portside handles the volume and brightness keys itself. Off, you see both."
    }

    /// One shelf hotkey row, with why it may not work under it.
    @ViewBuilder
    private func shelfHotkey(_ title: String, _ key: WritableKeyPath<AgentNotchSettings, HotkeyChord?>) -> some View {
        HotkeyRecorderButton(title: title, chord: preferences[keyPath: key], defaultChord: nil) { chord in
            model.updateAgentNotch { $0[keyPath: key] = chord }
        }
        if let chord = preferences[keyPath: key], let warning = hotkeyWarning(title, chord) {
            Label { Text(warning).helperStyle() } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }
    }

    private func hotkeyWarning(_ title: String, _ chord: HotkeyChord) -> String? {
        let shelf: [(name: String, chord: HotkeyChord?)] = [
            ("Open or close the shelf", preferences.shelfToggleHotkey), ("Open on Files", preferences.shelfFilesHotkey),
            ("Search clipboard", preferences.shelfClipboardHotkey),
        ].filter { $0.name != title }
        let portside = [("Open Settings", model.settingsHotkey), ("Command Center", model.commandCenterHotkey),
                        ("App Switcher", model.switcherHotkey)] + shelf
        return HotkeyConflicts.conflict(for: chord, system: HotkeyConflicts.systemHotkeys(), portside: portside)
            ?? hotkeyStatus.failures[title]
    }

    private var hotkeysSummary: String {
        let set = [preferences.shelfToggleHotkey, preferences.shelfFilesHotkey, preferences.shelfClipboardHotkey].compactMap { $0 }
        return set.isEmpty ? "None set" : set.map(\.displayString).joined(separator: ", ")
    }

    private var alertsSummary: String {
        let alerts = settingsList([("Agents", preferences.alertAgents), ("battery", preferences.alertBattery),
                                   ("AirPods", preferences.alertAirPods), ("weather", preferences.alertWeather)], none: "No alerts")
        return preferences.meetingsOn(restricted: model.restrictedMode) ? "\(alerts), meetings" : alerts
    }

    private var musicSummary: String {
        guard preferences.showMedia else { return "Off" }
        var parts = [preferences.musicStyle == .vinyl ? "Vinyl" : "Album art"]
        if preferences.musicSeeking { parts.append("skip by dragging") }
        if preferences.musicTint { parts.append("album colors") }
        if preferences.musicBanner { parts.append("new song title") }
        return parts.joined(separator: ", ")
    }

    private var agentsSummary: String {
        let names: [(String, Bool)] = [("Claude", preferences.claude), ("Codex", preferences.codex), ("OpenCode", preferences.opencode),
                                       ("Cursor", preferences.cursor), ("Copilot", preferences.copilot),
                                       ("ChatGPT", preferences.chatgpt), ("Bionic", preferences.bionic)]
        let on = names.filter(\.1).map(\.0)
        let who = on.count == names.count ? "All agents" : on.isEmpty ? "No agents" : on.joined(separator: ", ")
        return "\(who), \(preferences.filter.title.lowercased())"
    }

    private func agentToggle(_ title: String, _ provider: String?, _ key: WritableKeyPath<AgentNotchSettings, Bool>) -> some View {
        Toggle(isOn: binding(key)) {
            HStack(spacing: 8) {
                // Its own app's icon, or a letter for an agent that only
                // runs inside other apps (its icon would be theirs).
                Group {
                    if let provider {
                        ProviderLogo(provider: .named(provider), side: 18)
                    } else {
                        Text(title.prefix(1))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .frame(width: 18, height: 18)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .accessibilityHidden(true)
                Text(title)
            }
        }
    }

    private func shelfPageRow(_ page: NotchShelfPage, index: Int) -> some View {
        let pages = preferences.shelfPages
        let needsClipboard = page == .clipboard && !model.clipboardHistoryOn
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: page.symbol).frame(width: 18).foregroundStyle(.secondary)
                Toggle(page.title, isOn: Binding(get: { pages.isOn(page) }, set: { on in model.updateAgentNotch { $0.shelfPages.setOn(page, on) } }))
                Button { model.updateAgentNotch { $0.shelfPages.move(page, by: -1) } } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(.borderless).disabled(index == 0).accessibilityLabel("Move \(page.title) earlier")
                Button { model.updateAgentNotch { $0.shelfPages.move(page, by: 1) } } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).disabled(index == pages.order.count - 1).accessibilityLabel("Move \(page.title) later")
            }
            if page == .airPods {
                Text("Shows while AirPods or Beats are connected.").helperStyle()
            }
            if needsClipboard {
                HStack {
                    Text("Shows Clipboard History, which is off. The tab stays hidden until it is on.").helperStyle()
                    Spacer()
                    Button("Clipboard History…", action: openClipboardSettings)
                }
            }
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<AgentNotchSettings, Value>) -> Binding<Value> {
        Binding(get: { model.agentNotchSettings[keyPath: key] }, set: { value in model.updateAgentNotch { $0[keyPath: key] = value } })
    }

    /// Same continuous `SettingsSlider` as Dock and Appearance: no tick marks,
    /// fixed label and value columns, live update while dragging.
    private func slider(_ title: String, _ key: WritableKeyPath<AgentNotchSettings, Double>,
                        _ range: ClosedRange<Double>, unit: String = "",
                        percent: Bool = false, milliseconds: Bool = false) -> some View {
        SettingsSlider(
            title: title,
            value: preferences[keyPath: key],
            range: range,
            snap: percent ? 0.01 : milliseconds ? 0.05 : 1,
            format: { value in
                if percent { return "\(Int((value * 100).rounded()))%" }
                if milliseconds { return settingsSeconds(value) }
                return "\(Int(value.rounded())) \(unit)"
            },
            set: { value, persist in model.updateAgentNotch({ $0[keyPath: key] = value }, persist: persist) }
        )
    }
}
