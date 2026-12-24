import AppKit
import SwiftUI

/// Module switches and permissions, shown where each feature lives instead of
/// on one pane: a tool's pane lists its own modules, General lists the
/// permissions and Restricted mode. Live state is re-read when a pane appears
/// and when Portside becomes active again (back from System Settings);
/// nothing polls and nothing is requested without a button press.
struct IntegrationsLiveModifier: ViewModifier {
    @ObservedObject var integrations: IntegrationSettings
    @ObservedObject private var accessibility = AccessibilityTrust.shared

    func body(content: Content) -> some View {
        content
            .onAppear { reloadAll() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                reloadAll()
            }
            // The OS posts an Accessibility change; AccessibilityTrust relays it.
            .onChange(of: accessibility.isTrusted) { integrations.reload() }
    }

    /// Module rows, permissions, and the local model's availability (read
    /// only while Local Intelligence is on).
    private func reloadAll() {
        integrations.reload()
        if let router = integrations.intelligence {
            Task { await router.refreshAvailability() }
        }
    }
}

extension View {
    func keepsIntegrationsCurrent(_ integrations: IntegrationSettings) -> some View {
        modifier(IntegrationsLiveModifier(integrations: integrations))
    }
}

/// The switches for a set of modules, each with its state, the permissions it
/// needs and what happens without them.
struct ModuleRowsSection: View {
    @ObservedObject var integrations: IntegrationSettings
    let ids: [ModuleID]
    var title: String?
    var footer: String?

    private var rows: [IntegrationSettings.ModuleRow] {
        integrations.modules.filter { ids.contains($0.id) }
    }

    var body: some View {
        if !rows.isEmpty {
            Section {
                ModuleRows(integrations: integrations, ids: ids)
            } header: {
                if let title { Text(title) }
            } footer: {
                if let footer { Text(footer).footerStyle() }
            }
        }
    }
}

/// The same switches as plain rows, to share a section or a fold with other
/// controls.
struct ModuleRows: View {
    @ObservedObject var integrations: IntegrationSettings
    let ids: [ModuleID]
    /// Shown before each title, by module.
    var symbols: [ModuleID: String] = [:]

    var body: some View {
        ForEach(ids.compactMap { id in integrations.modules.first { $0.id == id } }) { row in
            ModuleSettingsRow(row: row, symbol: symbols[row.id]) { integrations.setEnabled($0, for: row.id) }
        }
    }
}

/// Optional modules no pane claims, so a new module is never unreachable.
struct OtherModulesSection: View {
    @ObservedObject var integrations: IntegrationSettings

    static let claimed: Set<ModuleID> = [
        CommandCenterModule.moduleID, FilesModule.moduleID, ClipboardModule.moduleID,
        ShortcutsModule.moduleID, MenuBarModule.moduleID, LocalServersModule.moduleID,
        IntelligenceModule.moduleID, SwitcherModule.moduleID,
        WindowManagerModule.moduleID, OpenWindowsModule.moduleID, MenuCommandsModule.moduleID,
        ScheduleModule.moduleID, ScriptCommandsModule.moduleID, CurrencyRatesModule.moduleID, SnippetKeywordsModule.moduleID,
        MenuBarShelfModule.moduleID, MenuBarLayoutModule.moduleID, MenuBarReorderModule.moduleID,
    ]

    var body: some View {
        ModuleRowsSection(
            integrations: integrations,
            ids: integrations.modules.filter { !$0.isRequired && !Self.claimed.contains($0.id) }.map(\.id),
            title: "Other features"
        )
    }
}

/// General > Restricted mode: the restricted-mode switch, as rows for a fold.
struct WorkMacRows: View {
    @ObservedObject var integrations: IntegrationSettings

    var body: some View {
        Toggle(isOn: Binding(
            get: { integrations.restricted },
            set: { integrations.setRestricted($0) }
        )) {
            Text("Turn off features a work Mac may not allow")
            Text("Keeps off anything that runs scripts, captures the screen, adds to other apps' settings, indexes files or reads keys. The dock keeps working. Portside never changes macOS security or managed settings.")
                .helperStyle()
        }
    }
}

/// General > Permissions: every permission Portside can use, live, with one
/// button to set up the next missing one. Rows for a fold.
struct PermissionsRows: View {
    @ObservedObject var integrations: IntegrationSettings

    var body: some View {
        Group {
            PermissionSetupRow(
                next: integrations.missingPermissions.first,
                missing: integrations.missingPermissions.count,
                total: integrations.permissions.count,
                request: { integrations.request($0) }
            )
            ForEach(integrations.permissions) { row in
                PermissionSettingsRow(row: row, request: { integrations.request(row.scope) })
            }
            fullDiskAccessRow
            VStack(alignment: .leading, spacing: 3) {
                Button("Reset All Permissions…") { AccessibilityTrust.shared.confirmResetAll() }
                    .settingsAnchor("Reset All Permissions")
                Text("For when System Settings says a permission is on but Portside still says Not allowed. Clears them all so Portside can ask again. Full Disk Access is not touched.")
                    .helperStyle()
            }
        }
    }

    /// Not a gate scope: nothing in Portside requires it, so there is no
    /// status to read. The button only opens System Settings.
    private var fullDiskAccessRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent("Full Disk Access", value: "Not required")
            Text("Optional. Helps with protected files such as the Trash. Only you can turn it on; Portside never asks for it.")
                .helperStyle()
            Button("Open Full Disk Access") { TrashController.openFullDiskAccessSettings() }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Local Intelligence: the provider and its live availability. The switch
/// is the module row above; these rows only report and recheck.
struct IntelligenceSettingsRows: View {
    @ObservedObject var router: ModelRouter

    var body: some View {
        Group {
            LabeledContent("Model", value: router.provider.displayName)
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent("Status") {
                    Label(router.state.label, systemImage: router.state.symbol)
                        .foregroundStyle(router.state == .ready ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                }
                Text(router.state.detail).helperStyle()
            }
            .accessibilityElement(children: .combine)
            Button("Check Again") {
                Task { await router.refreshAvailability() }
            }
            .disabled(!canCheck)
            .accessibilityHint("Asks the local provider whether it can run. Nothing is downloaded or sent.")
        }
    }

    private var canCheck: Bool {
        switch router.state {
        case .disabled, .checking, .busy: return false
        default: return true
        }
    }
}

/// Menu Bar Layout: your menu bar to drag icons around in, and what is in the
/// way of that.
struct MenuBarLayoutSection: View {
    @ObservedObject var service: MenuBarLayoutService
    let look: MenuBarLook
    /// Lets Portside reorder without the pointer. Nil where macOS has no such file.
    let orderFile: MenuBarFileGrant?
    @State private var confirmsReset = false

    private var note: String {
        if let title = service.movingTitle { return "Moving \(title) in your menu bar…" }
        if let status = service.status { return status }
        return service.stillShownNames.isEmpty ? "Drag icons to arrange them." : MenuBarSystemExtra.stillShown(service.stillShownNames)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            // Two lines tall always, so a long message never moves the bars.
            Text(note).helperStyle().lineLimit(2).frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .leading)
            if service.isBusy { ProgressView().controlSize(.small) }
            Button("Undo") { service.undo() }
                .disabled(!service.canUndo)
                .help("Take back the last change")
            Menu {
                Button("Read Menu Bar Again") { Task { await service.refresh() } }
                Button("Copy Layout") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(service.exportedLayout, forType: .string)
                }
                Divider()
                Button("Reset Layout…") { confirmsReset = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(service.isBusy)
            .accessibilityLabel("More layout actions")
        }
        .confirmationDialog("Reset your menu bar layout?", isPresented: $confirmsReset) {
            Button("Reset Layout", role: .destructive) { Task { await service.resetToNative() } }
        } message: {
            Text("Every icon goes back to Visible, in the order from before Portside changed it. This can't be undone.")
        }
    }

    var body: some View {
        if service.isActive {
            Section {
                if service.accessDenied {
                    Text("Portside needs Accessibility to see your menu bar items. Allow it in General > Permissions.").helperStyle()
                } else if service.rows.isEmpty {
                    Text("Looking for menu bar items.").helperStyle()
                } else if let blocked = service.hidingBlockedReason {
                    Text("\(blocked) Until then every item stays in the menu bar, whatever its section here.").helperStyle().foregroundStyle(.orange)
                } else if !service.barsReady, !service.hidesByMembership {
                    Text("Portside cannot find its separators in the menu bar. Turn the shelf off from its menu bar control (right-click) and on again here.").helperStyle()
                }
                if service.driftCount > 0 {
                    HStack {
                        Text("\(service.driftCount) item\(service.driftCount == 1 ? " is" : "s are") not where you put \(service.driftCount == 1 ? "it" : "them").").helperStyle()
                        Spacer()
                        Button("Put Back") { Task { await service.apply(onlySaved: true) } }.disabled(service.isBusy)
                    }
                }
                MenuBarArrangeEditor(service: service, look: look)
                footer
                if let orderFile { MenuBarPointerRow(grant: orderFile) }
            }
            .task { await service.beginEditing() }
            .onDisappear { service.endEditing() }
            // The bar can change while Settings is open: a Command-drag, or an
            // app that starts or quits.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in service.rereadSoon() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in service.rereadSoon() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in service.rereadSoon() }
            let offScreen = service.rows.filter(\.isOffScreen)
            if !offScreen.isEmpty {
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: MenuBarArrangeGrid.tile.width), spacing: 2)], alignment: .leading, spacing: 2) {
                        ForEach(offScreen) { MenuBarArrangeTile(row: $0, section: nil, service: service, isHovered: false).help($0.slot.item.displayTitle) }
                    }
                } header: {
                    Text("Off screen").settingsAnchor("Off screen")
                } footer: {
                    Text("macOS has no room to draw these, usually because of the notch. Hide a few icons to make room.").footerStyle()
                }
            }
        }
    }
}

/// Offered until the file is allowed: without it, a new place for a visible
/// icon takes a real Command-drag.
private struct MenuBarPointerRow: View {
    @ObservedObject var grant: MenuBarFileGrant

    var body: some View {
        Group {
            if !grant.isGranted {
                LabeledContent {
                    Button("Allow…") { grant.request() }
                } label: {
                    Text("Reorder without moving your pointer")
                    Text("Until you allow the file where macOS keeps the order, Portside moves visible icons with your pointer.").helperStyle()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in grant.check() }
    }
}

/// Choices kept for apps that are not in the menu bar now. Known only after
/// the bar is read, so it comes last and folded: arriving late moves nothing.
struct MenuBarMissingSection: View {
    @ObservedObject var service: MenuBarLayoutService

    var body: some View {
        if !service.missing.isEmpty {
            Section {
                DisclosureGroup("\(service.missing.count) saved layout\(service.missing.count == 1 ? "" : "s") for apps not in the menu bar") {
                    ForEach(service.missing, id: \.self) { id in
                        HStack {
                            Text(MenuBarLayoutService.appName(forItem: id)).lineLimit(1)
                            Text(id).helperStyle().lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Forget") { service.forget(id) }.disabled(service.isBusy)
                        }
                    }
                    Button("Forget All") { service.forgetMissing() }.disabled(service.isBusy)
                }
            } footer: {
                Text("Where you put these items, kept so they go back there when their app runs again. Forget drops the choice.").footerStyle()
            }
        }
    }
}

/// One module: its switch (or "Always on") and what it does. The switch says
/// on or off, so a status line shows only when something is in the way.
struct ModuleSettingsRow: View {
    let row: IntegrationSettings.ModuleRow
    var symbol: String?
    /// Plainer words than the module's own name, where the pane has them.
    var title: String?
    let setEnabled: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if row.isRequired {
                LabeledContent {
                    Text("Always on")
                } label: {
                    Text(title ?? row.title)
                    if !row.summary.isEmpty { Text(row.summary).helperStyle() }
                }
                .accessibilityElement(children: .combine)
            } else {
                Toggle(isOn: Binding(get: { row.isEnabled }, set: setEnabled)) {
                    if let symbol {
                        HStack(spacing: 10) {
                            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(title ?? row.title)
                                Text(row.summary).helperStyle()
                            }
                        }
                    } else {
                        Text(title ?? row.title)
                        if !row.summary.isEmpty { Text(row.summary).helperStyle() }
                    }
                }
                .disabled(!row.canToggle)
                .accessibilityValue(status)
                .accessibilityHint(row.isRestricted ? "Held off by restricted mode." : "")
            }
            if !row.isRequired, needsAttention {
                statusLine
            }
        }
    }

    /// Turned on but not working, or held off.
    private var needsAttention: Bool {
        if row.isRestricted { return true }
        switch row.state {
        case .running, .disabled: return false
        case .waiting, .failed: return true
        }
    }

    private var statusLine: some View {
        Label(status, systemImage: statusSymbol)
            .font(.system(size: 12))
            .foregroundStyle(row.isRestricted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
    }

    private var status: String {
        if row.isRestricted { return "Kept off by Restricted mode (General)" }
        switch row.state {
        case .running: return "On"
        case .disabled: return "Off"
        case .waiting(let reason): return "Not running yet: \(reason)"
        case .failed(let reason): return "Could not start: \(reason)"
        }
    }

    private var statusSymbol: String {
        if row.isRestricted { return "lock" }
        switch row.state {
        case .running: return "checkmark.circle"
        case .disabled: return "circle"
        case .waiting: return "clock"
        case .failed: return "exclamationmark.triangle"
        }
    }
}

/// Asks for the next missing permission, one at a time. macOS lets only you
/// turn these on, so this cannot grant anything. Coming back from System
/// Settings reloads the pane, which moves it to the next one; nothing polls.
private struct PermissionSetupRow: View {
    let next: IntegrationSettings.PermissionRow?
    let missing: Int
    let total: Int
    let request: (PermissionScope) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Set Up Permissions", value: "\(total - missing) of \(total) allowed")
            if let next {
                Text("macOS lets only you turn these on. Portside asks for one at a time. If one still says Not allowed after you turn it on, quit and reopen Portside.")
                    .helperStyle()
                HStack {
                    Button("Allow \(next.scope.description)…") { request(next.scope) }
                        .accessibilityHint("Asks macOS for \(next.scope.description). \(missing) still to allow.")
                    if next.scope.hasPrivacyPane {
                        Button("Open Settings") { next.scope.openPrivacyPane() }
                    }
                }
            }
        }
    }
}

/// One permission scope: live status, what it is for, what still works
/// without it, and explicit actions.
private struct PermissionSettingsRow: View {
    let row: IntegrationSettings.PermissionRow
    let request: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                LabeledContent(row.scope.description) {
                    Label(row.state.label, systemImage: row.state == .granted ? "checkmark.circle" : "exclamationmark.circle")
                        .foregroundStyle(row.state == .granted ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                }
                Text(row.scope.purpose).helperStyle()
                if row.state != .granted {
                    Text(row.scope.fallback).helperStyle()
                }
            }
            .accessibilityElement(children: .combine)
            if row.state != .granted {
                HStack {
                    if row.canRequest {
                        Button("Request Access…", action: request)
                            .accessibilityHint("Asks macOS for \(row.scope.description). Nothing changes until you allow it.")
                    }
                    if row.scope.hasPrivacyPane {
                        Button("Open \(row.scope.description) Settings") { row.scope.openPrivacyPane() }
                    }
                }
            }
        }
    }
}
