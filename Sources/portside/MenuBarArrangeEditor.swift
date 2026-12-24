import SwiftUI

/// Where the icons of the layout editor sit, and where a dragged one would
/// land. Lines are right-aligned like a menu bar. Pure.
struct MenuBarArrangeGrid: Equatable {
    static let tile = CGSize(width: 34, height: 30)
    static let gap: CGFloat = 2
    static let step = CGSize(width: tile.width + gap, height: tile.height + gap)

    var width: CGFloat

    var perLine: Int { max(Int((width + Self.gap) / Self.step.width), 1) }

    func lines(_ count: Int) -> Int { max((count + perLine - 1) / perLine, 1) }
    func height(_ count: Int) -> CGFloat { CGFloat(lines(count)) * Self.step.height - Self.gap }

    /// The left edge of a line holding part of `count` icons.
    private func lineStart(_ line: Int, count: Int) -> CGFloat {
        let inLine = min(count - line * perLine, perLine)
        return width - (CGFloat(max(inLine, 0)) * Self.step.width - Self.gap)
    }

    func center(_ index: Int, count: Int) -> CGPoint {
        let line = index / perLine
        return CGPoint(
            x: lineStart(line, count: count) + CGFloat(index % perLine) * Self.step.width + Self.tile.width / 2,
            y: CGFloat(line) * Self.step.height + Self.tile.height / 2
        )
    }

    /// The slot for an icon dropped at `point`, with `count` including it.
    func index(at point: CGPoint, count: Int) -> Int {
        let line = min(max(Int(point.y / Self.step.height), 0), lines(count) - 1)
        let column = Int(((point.x - lineStart(line, count: count)) / Self.step.width).rounded(.down))
        return min(max(line * perLine + min(max(column, 0), perLine - 1), 0), max(count - 1, 0))
    }
}

/// The three sections as bars, in one view so an icon can be dragged between
/// them. The others make room as it moves; nothing is saved until release.
struct MenuBarArrangeEditor: View {
    @ObservedObject var service: MenuBarLayoutService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    typealias Row = MenuBarLayoutService.Row

    private struct Drag: Equatable {
        var id: String
        var point: CGPoint
        /// From the pointer to the icon's middle, so it does not jump.
        var grab: CGSize
        var section: MenuBarSection
        var index: Int
        var isOutside = false
    }

    private static let space = "menuBarArrange"
    private static let inset: CGFloat = 6
    /// How far off the bars a release still counts.
    private static let reach: CGFloat = 40

    @State private var drag: Drag?
    /// A press that began on nothing draggable, ignored until it ends.
    @State private var isIgnoring = false
    @State private var hovered: String?
    @State private var bars: [MenuBarSection: CGRect] = [:]

    private var motion: Animation? { reduceMotion ? nil : .snappy(duration: 0.2) }

    private func saved(_ section: MenuBarSection) -> [Row] {
        service.rows.filter { $0.isListed && $0.section == section }
    }

    /// The section as drawn now, with the dragged icon where it would land.
    private func shown(_ section: MenuBarSection) -> [Row] {
        let rows = saved(section)
        guard let drag, !drag.isOutside, let row = service.rows.first(where: { $0.id == drag.id }) else { return rows }
        var rest = rows.filter { $0.id != drag.id }
        if drag.section == section { rest.insert(row, at: min(drag.index, rest.count)) }
        return rest
    }

    private func grid(_ section: MenuBarSection) -> MenuBarArrangeGrid {
        MenuBarArrangeGrid(width: max((bars[section]?.width ?? 480) - Self.inset * 2, 40))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(MenuBarSection.allCases) { section in
                VStack(alignment: .leading, spacing: 5) {
                    header(section)
                    bar(section)
                    notes(section)
                }
            }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .topLeading) { floating }
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(BarFrames.self) { bars = $0 }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space)).onChanged(moved).onEnded(dropped))
        .animation(motion, value: drag.map { "\($0.section) \($0.index) \($0.isOutside)" })
        .animation(motion, value: service.rows.map { "\($0.id) \($0.section)" })
    }

    // MARK: Drag

    private func moved(_ value: DragGesture.Value) {
        guard !isIgnoring else { return }
        if var next = drag {
            next.point = value.location
            let middle = CGPoint(x: value.location.x + next.grab.width, y: value.location.y + next.grab.height)
            if let section = section(at: middle), let bar = bars[section] {
                let count = saved(section).filter { $0.id != next.id }.count + 1
                next.section = section
                next.index = grid(section).index(at: CGPoint(x: middle.x - bar.minX - Self.inset, y: middle.y - bar.minY - Self.inset), count: count)
                next.isOutside = false
            } else {
                next.isOutside = true
            }
            drag = next
            return
        }
        guard !service.isBusy, let (row, section, index) = icon(at: value.startLocation), row.canDrag, let bar = bars[section] else {
            isIgnoring = true
            return
        }
        let center = grid(section).center(index, count: saved(section).count)
        let grab = CGSize(width: bar.minX + Self.inset + center.x - value.startLocation.x, height: bar.minY + Self.inset + center.y - value.startLocation.y)
        hovered = nil
        drag = Drag(id: row.id, point: value.location, grab: grab, section: section, index: index)
    }

    private func dropped(_ value: DragGesture.Value) {
        isIgnoring = false
        guard let drag else { return }
        let order = shown(drag.section).map(\.id)
        let unchanged = order == saved(drag.section).map(\.id)
        guard !drag.isOutside, !unchanged else {
            self.drag = nil
            return
        }
        // The service lists the new order before its first wait, so the icons
        // never spring back in between.
        Task {
            let result = Task { await service.arrange(drag.id, into: drag.section, order: order) }
            await Task.yield()
            self.drag = nil
            _ = await result.value
        }
    }

    /// The bar under a point, or the nearest one within reach.
    private func section(at point: CGPoint) -> MenuBarSection? {
        let near = bars.map { section, frame -> (MenuBarSection, CGFloat) in
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            return (section, hypot(dx, dy))
        }.min { $0.1 < $1.1 }
        guard let near, near.1 <= Self.reach else { return nil }
        return near.0
    }

    private func icon(at point: CGPoint) -> (Row, MenuBarSection, Int)? {
        guard let section = bars.first(where: { $0.value.contains(point) })?.key, let bar = bars[section] else { return nil }
        let rows = saved(section), grid = grid(section)
        for (index, row) in rows.enumerated() {
            let center = grid.center(index, count: rows.count)
            let x = bar.minX + Self.inset + center.x, y = bar.minY + Self.inset + center.y
            if abs(point.x - x) <= MenuBarArrangeGrid.step.width / 2, abs(point.y - y) <= MenuBarArrangeGrid.step.height / 2 { return (row, section, index) }
        }
        return nil
    }

    // MARK: Parts

    private func subtitle(_ section: MenuBarSection) -> String {
        switch section {
        case .visible: return service.hidesByMembership ? "Same order as your menu bar." : "Always in the menu bar."
        case .hidden: return "Shown when you open the menu bar."
        case .alwaysHidden:
            return service.hidesByMembership
                ? "Shown only when you double-click the menu bar or Option-click its icon."
                : "Option-click Portside's icon to show these. Resets when Portside quits."
        }
    }

    private func header(_ section: MenuBarSection) -> some View {
        HStack(spacing: 8) {
            Label(section.title, systemImage: section.symbolName).font(.system(size: 12, weight: .semibold))
            Text(subtitle(section)).helperStyle().lineLimit(1)
            Spacer()
            if section == .alwaysHidden, !service.hidesByMembership {
                Toggle("Always Hidden", isOn: Binding(get: { service.alwaysHiddenOn }, set: { service.setAlwaysHidden($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(service.isBusy)
                    .accessibilityLabel("Always Hidden section")
            }
        }
        .settingsAnchor(section.title)
    }

    private func bar(_ section: MenuBarSection) -> some View {
        let rows = shown(section)
        let grid = grid(section)
        let isTarget = drag.map { $0.section == section && !$0.isOutside } ?? false
        return ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                Group {
                    if drag?.id == row.id, drag?.isOutside == false {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .frame(width: 28, height: 28)
                    } else {
                        MenuBarArrangeTile(row: row, section: section, service: service, isHovered: hovered == row.id && drag == nil) { inside in
                            if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
                        }
                        .opacity(drag?.id == row.id ? 0.3 : 1)
                    }
                }
                .position(grid.center(index, count: rows.count))
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: grid.height(rows.count))
        .padding(Self.inset)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(isTarget ? 0.11 : 0.06)))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.accentColor.opacity(isTarget ? 0.8 : 0), lineWidth: 1.5) }
        .overlay { if rows.isEmpty { Text("Drag icons here").helperStyle() } }
        .background(GeometryReader { Color.clear.preference(key: BarFrames.self, value: [section: $0.frame(in: .named(Self.space))]) })
        .contentShape(Rectangle())
    }

    @ViewBuilder private func notes(_ section: MenuBarSection) -> some View {
        if section == .visible, service.controlStaysAtEnd {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(MenuBarSystemExtra.controlStaysNote).helperStyle()
            }
        }
        if section == .visible, !service.cannotHideNames.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(MenuBarSystemExtra.cannotHide(service.cannotHideNames)).helperStyle()
                Spacer()
                Button("Open Menu Bar Settings") { NSWorkspace.shared.open(MenuBarSystemExtra.settingsURL) }
                    .controlSize(.small)
                    .help("Turn these off in System Settings")
            }
        }
        if section == .hidden, !service.stillShownNames.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(MenuBarSystemExtra.stillShown(service.stillShownNames)).helperStyle()
            }
        }
        if section == .hidden, let note = service.portsideHiddenNote {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(note).helperStyle()
            }
        }
    }

    /// The dragged icon under the pointer, or the name of a hovered one.
    @ViewBuilder private var floating: some View {
        if let drag, let row = service.rows.first(where: { $0.id == drag.id }) {
            MenuBarArrangeIcon(row: row)
                .frame(width: 26, height: 26)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .position(x: drag.point.x + drag.grab.width, y: drag.point.y + drag.grab.height)
                .animation(nil, value: drag.point)
                .allowsHitTesting(false)
        } else if let hovered, let (row, section, index) = place(of: hovered), let bar = bars[section] {
            let center = grid(section).center(index, count: saved(section).count)
            Text(row.slot.item.displayTitle)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
                .position(x: min(max(bar.minX + Self.inset + center.x, 70), bar.maxX - 70), y: bar.minY + Self.inset + center.y - 27)
                .allowsHitTesting(false)
        }
    }

    private func place(of id: String) -> (Row, MenuBarSection, Int)? {
        for section in MenuBarSection.allCases {
            let rows = saved(section)
            if let index = rows.firstIndex(where: { $0.id == id }) { return (rows[index], section, index) }
        }
        return nil
    }

    private struct BarFrames: PreferenceKey {
        static let defaultValue: [MenuBarSection: CGRect] = [:]
        static func reduce(value: inout [MenuBarSection: CGRect], nextValue: () -> [MenuBarSection: CGRect]) {
            value.merge(nextValue()) { _, new in new }
        }
    }
}

/// An item's picture: its app's icon, or Apple's symbol for its own items.
struct MenuBarArrangeIcon: View {
    let row: MenuBarLayoutService.Row

    var body: some View {
        if !MenuBarSystemExtra.isTimeMachine(row.slot.item), let image = row.slot.item.menuBarIcon {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: MenuBarSystemExtra.isTimeMachine(row.slot.item)
                ? MenuBarSystemExtra.timeMachineSymbol
                : MenuBarSystemExtra.symbol(for: row.slot.item.ownerBundleID))
                .resizable().scaledToFit().foregroundStyle(.secondary).padding(2)
        }
    }
}

/// One item at menu bar size. `section` is nil for an item off screen.
struct MenuBarArrangeTile: View {
    let row: MenuBarLayoutService.Row
    let section: MenuBarSection?
    @ObservedObject var service: MenuBarLayoutService
    let isHovered: Bool
    var onHover: (Bool) -> Void = { _ in }

    private var title: String { row.slot.item.displayTitle }

    /// Why it stays put, or a note about opening it.
    private var note: String? { row.blockedReason ?? service.menuBarOnlyNote(for: row) }

    private func move(_ target: MenuBarSection) { Task { await service.drop(row.id, into: target) } }

    var body: some View {
        MenuBarArrangeIcon(row: row)
            .frame(width: 22, height: 22)
            .frame(width: MenuBarArrangeGrid.tile.width, height: MenuBarArrangeGrid.tile.height)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(isHovered ? 0.13 : 0)))
            .overlay(alignment: .bottomTrailing) {
                if !row.canDrag, !row.isOffScreen {
                    Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(.secondary)
                }
            }
            .opacity(row.canDrag ? 1 : 0.45)
            .contentShape(Rectangle())
            .onHover(perform: onHover)
            .help(note ?? "")
            .contextMenu {
                ForEach(MenuBarSection.allCases) { target in
                    Button("Move to \(target.title)") { move(target) }
                        .disabled(service.isBusy || !row.canDrag || target == section)
                }
                if !service.groups.isEmpty {
                    Menu("Group") {
                        Button("None") { service.setGroup(nil, forItem: row.id) }
                        ForEach(service.groups) { group in
                            Button(service.groupID(forItem: row.id) == group.id ? "\u{2713} \(group.name)" : group.name) { service.setGroup(group.id, forItem: row.id) }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title + (row.blockedReason.map { ". \($0)" } ?? ""))
            .accessibilityAction(named: "Move left") { Task { await service.nudge(row.id, by: -1) } }
            .accessibilityAction(named: "Move right") { Task { await service.nudge(row.id, by: 1) } }
            .accessibilityAction(named: "Move to Visible") { move(.visible) }
            .accessibilityAction(named: "Move to Hidden") { move(.hidden) }
            .accessibilityAction(named: "Move to Always Hidden") { move(.alwaysHidden) }
    }
}
