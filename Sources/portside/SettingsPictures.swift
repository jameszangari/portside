import SwiftUI

// Pictures for Settings that are drawn with the app's own parts (the dock's
// background, real icons, badges and widget tiles), so what they show is what
// the setting does. Like the previews, they read no system state.

// MARK: - Sample apps

/// Apps every Mac has, for pictures that need real icons.
enum SettingsSampleApps {
    static let urls: [URL] = [
        "/System/Applications/Mail.app", "/System/Applications/Calendar.app", "/System/Applications/Photos.app",
        "/System/Applications/Music.app", "/System/Applications/Notes.app", "/System/Applications/Maps.app",
    ].filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
}

private struct SampleIcon: View {
    let index: Int
    let size: CGFloat
    @ObservedObject private var icons = IconCache.shared

    var body: some View {
        if SettingsSampleApps.urls.indices.contains(index) {
            Image(nsImage: icons.icon(for: SettingsSampleApps.urls[index]))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).fill(.secondary).frame(width: size, height: size)
        }
    }
}

// MARK: - Dock look

/// A short dock in the current look: background, corners, icon size and gap,
/// magnification and badge. Life size, scaled down only when it would not
/// fit.
struct DockLookPreview: View {
    @ObservedObject var dockModel: DockModel
    /// The size the dock draws at, which can be smaller than the saved one.
    let iconSize: CGFloat

    static let height: CGFloat = 150
    private static let maxWidth: CGFloat = 440
    private static let count = 5
    /// The icon the pointer is on when Magnification is on.
    private static let pointed = 2

    /// Neighbors grow about halfway, like the dock's magnifier.
    private func side(_ index: Int) -> CGFloat {
        let base = iconSize
        guard dockModel.magnificationEnabled, dockModel.magnifiedSize > base else { return base }
        let share: CGFloat = switch abs(index - Self.pointed) { case 0: 1; case 1: 0.45; default: 0 }
        return (base + (dockModel.magnifiedSize - base) * share)
    }

    var body: some View {
        let base = iconSize
        let padding: CGFloat = 5
        let sides = (0..<Self.count).map(side)
        let width = sides.reduce(0, +) + dockModel.iconGap * CGFloat(Self.count - 1) + 2 * padding
        let height = (sides.max() ?? base) + 2 * padding
        let scale = min(1, Self.maxWidth / width, (Self.height - 20) / height)
        return ZStack(alignment: .bottom) {
            PreviewDesktop()
            HStack(alignment: .bottom, spacing: dockModel.iconGap) {
                ForEach(0..<Self.count, id: \.self) { index in
                    let side = sides[index]
                    SampleIcon(index: index, size: side)
                        .overlay(alignment: .topTrailing) {
                            if index == 0, dockModel.showBadges {
                                DockBadgeLabel(text: "3", iconSize: side, style: dockModel.badgeStyle)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if index == Self.pointed, dockModel.magnificationEnabled {
                                Image(systemName: "cursorarrow")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.white)
                                    .shadow(color: .black, radius: 1)
                                    .padding(side * 0.1)
                            }
                        }
                }
            }
            .padding(.horizontal, padding)
            .padding(.bottom, padding)
            .background(alignment: .bottom) {
                Color.clear
                    .frame(height: base + 2 * padding)
                    .dockBackground(dockModel.look)
            }
            .fixedSize()
            .scaleEffect(scale, anchor: .bottom)
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 0.5))
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the dock with these sizes and colors")
    }
}

/// Three apps drawn in one icon style, whichever style the dock uses now.
struct IconStylePicture: View {
    let style: IconStyle
    /// Redraws when the system's icon style changes.
    @ObservedObject private var icons = IconCache.shared

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SettingsSampleApps.urls.prefix(3), id: \.self) { url in
                Image(nsImage: IconCache.source(for: url, style: style))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)
            }
        }
    }
}

// MARK: - Groups

/// A group in the dock, closed or opened into its grid.
struct GroupPreviewCard: View {
    let opensOnHover: Bool
    @State private var open = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsPreviewCard(
            title: "What a group looks like",
            summary: "A group keeps several apps in one dock tile. It opens into a small grid when you \(opensOnHover ? "point at" : "click") it.",
            actions: AnyView(
                Button(open ? "Close Group" : "Open Group") {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { open.toggle() }
                }
                .controlSize(.small)
            )
        ) {
            ZStack(alignment: .bottom) {
                PreviewDesktop()
                VStack(spacing: 6) {
                    if open {
                        HStack(spacing: 8) {
                            ForEach(0..<4, id: \.self) { SampleIcon(index: $0, size: 32) }
                        }
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                    }
                    HStack(spacing: 8) {
                        SampleIcon(index: 4, size: 34)
                        tile
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "cursorarrow").foregroundStyle(.white).shadow(color: .black, radius: 1).offset(x: 3, y: 4)
                            }
                        SampleIcon(index: 5, size: 34)
                    }
                    .padding(6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.bottom, 8)
            }
        }
    }

    private var tile: some View {
        VStack(spacing: 2) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 2) { ForEach(0..<2, id: \.self) { SampleIcon(index: row * 2 + $0, size: 13) } }
            }
        }
        .frame(width: 34, height: 34)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Keys

/// What keys do, as key caps with a few words each, instead of a paragraph.
struct SettingsKeyHints: View {
    let hints: [(keys: String, meaning: String)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(hints, id: \.meaning) { hint in
                HStack(spacing: 8) {
                    Text(hint.keys)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
                    Text(hint.meaning).helperStyle()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Widgets

/// What a widget that is off would look like: its own tile with made-up
/// values. Nothing is read or started for it.
enum WidgetSamples {
    @ViewBuilder static func tile(_ kind: String) -> some View {
        switch kind {
        case ClockWidget.kind: ClockWidget().body
        case CalendarWidget.kind: CalendarWidget.sample
        case WeatherWidget.kind: WeatherWidget.sample
        case SystemStatsWidget.kind: SystemStatsWidget.bothSample
        case CPUWidget.kind: SystemStatsWidget.cpuSample
        case MemoryWidget.kind: SystemStatsWidget.memorySample
        case BatteryWidget.kind: BatteryWidget.sample
        case NowPlayingWidget.kind: NowPlayingView(track: song) { _ in }
        case AgentStatusWidget.kind:
            AgentStatusView(summary: AgentSummary(provider: .named("claude"), running: 0, done: 1, projects: ["website"], hosts: ["Terminal"]))
        case UsageWidget.kind: UsageView(usage: usage)
        default: EmptyView()
        }
    }

    /// One line under the widget's name.
    static func about(_ kind: String) -> String {
        switch kind {
        case ClockWidget.kind: "The time and date"
        case CalendarWidget.kind: "Today and your next event"
        case WeatherWidget.kind: "The temperature outside"
        case SystemStatsWidget.kind: "Processor and memory use, side by side"
        case CPUWidget.kind: "How busy the processor is"
        case MemoryWidget.kind: "How much memory is in use"
        case BatteryWidget.kind: "Charge left, and when it is charging"
        case NowPlayingWidget.kind: "The song that is playing"
        case AgentStatusWidget.kind: "Coding agents: working, done or waiting"
        case UsageWidget.kind: "How much of your AI plans you have used"
        default: ""
        }
    }

    private static let song: NowPlayingWidget.Track = {
        let art = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSGradient(starting: .systemPink, ending: .systemIndigo)?.draw(in: rect, angle: 45)
            return true
        }
        return NowPlayingWidget.Track(id: "sample", title: "Song title", artist: "Artist", artwork: art, artworkURL: nil,
                                      isPlaying: false, player: NowPlayingWidget.players[0])
    }()

    private static let usage = [
        ProviderUsage(provider: .named("claude"), windows: [UsageWindow(label: "5h", percent: 42, resetsAt: nil),
                                                            UsageWindow(label: "7d", percent: 68, resetsAt: nil)], note: nil),
        ProviderUsage(provider: .named("codex"), windows: [UsageWindow(label: "5h", percent: 12, resetsAt: nil),
                                                           UsageWindow(label: "7d", percent: 30, resetsAt: nil)], note: nil),
    ]
}
