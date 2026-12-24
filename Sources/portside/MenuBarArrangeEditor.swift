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

/// Your menu bar and the two hidden sections under it, in one view so an icon
/// can be dragged between them. The others make room as it moves, it settles
/// into its place on release, and nothing is saved until then.
struct MenuBarArrangeEditor: View {
    @ObservedObject var service: MenuBarLayoutService
    let look: MenuBarLook
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    typealias Row = MenuBarLayoutService.Row

    private struct Drag: Equatable {
        var id: String
        var point: CGPoint
        /// From the pointer to the icon's middle, so it does not jump.
        var grab: CGSize
        var section: MenuBarSection
        var index: Int
        /// Where it goes back to.
        let home: MenuBarSection
        let homeIndex: Int
        var isOutside = false
        /// Why the section under the pointer will not take it.
        var refusal: String?
        /// Released, and on its way to its place.
        var isLanding = false
        let token = UUID()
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

    /// Places taken before the first icon: Portside's own, which never moves.
    private func lead(_ section: MenuBarSection) -> Int { section == .visible && service.controlStaysAtEnd ? 1 : 0 }

    /// The middle of a place, in the editor's space.
    private func center(_ index: Int, count: Int, in section: MenuBarSection) -> CGPoint? {
        guard let bar = bars[section] else { return nil }
        let lead = lead(section)
        let center = grid(section).center(index + lead, count: count + lead)
        return CGPoint(x: bar.minX + Self.inset + center.x, y: bar.minY + Self.inset + center.y)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(MenuBarSection.allCases) { section in
                VStack(alignment: .leading, spacing: 6) {
                    header(section)
                    bar(section)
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
        // Picking up another icon while the last one settles.
        if drag?.isLanding == true { drag = nil }
        if var next = drag {
            next.point = value.location
            let middle = CGPoint(x: value.location.x + next.grab.width, y: value.location.y + next.grab.height)
            let target = section(at: middle)
            next.refusal = target.flatMap { service.refusal(next.id, into: $0) }
            if let target, next.refusal == nil, let bar = bars[target] {
                let others = saved(target).filter { $0.id != next.id }
                let lead = lead(target)
                let place = grid(target).index(at: CGPoint(x: middle.x - bar.minX - Self.inset, y: middle.y - bar.minY - Self.inset), count: others.count + 1 + lead) - lead
                next.section = target
                next.index = min(max(place, 0), service.lastPlace(for: next.id, in: target, among: others))
                next.isOutside = false
            } else {
                next.isOutside = true
            }
            drag = next
            return
        }
        guard !service.isBusy, let (row, section, index) = icon(at: value.startLocation), let center = center(index, count: saved(section).count, in: section) else {
            isIgnoring = true
            return
        }
        if let reason = row.blockedReason {
            isIgnoring = true
            service.explain(reason)
            return
        }
        hovered = nil
        drag = Drag(
            id: row.id, point: value.location, grab: CGSize(width: center.x - value.startLocation.x, height: center.y - value.startLocation.y),
            section: section, index: index, home: section, homeIndex: index
        )
    }

    private func dropped(_ value: DragGesture.Value) {
        isIgnoring = false
        guard var drag, !drag.isLanding else { return }
        if drag.isOutside {
            if let reason = drag.refusal { service.explain(reason) }
            (drag.section, drag.index, drag.isOutside) = (drag.home, drag.homeIndex, false)
        }
        self.drag = drag
        let order = shown(drag.section).map(\.id)
        let changed = order != saved(drag.section).map(\.id)
        drag.isLanding = true
        if let place = center(drag.index, count: order.count, in: drag.section) { (drag.point, drag.grab) = (place, .zero) }
        // The icon keeps its new place until it has settled, and by then the
        // service lists the new order, so nothing springs back in between.
        withAnimation(motion) { self.drag = drag } completion: {
            if self.drag?.token == drag.token { self.drag = nil }
        }
        if changed { Task { await service.arrange(drag.id, into: drag.section, order: order) } }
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
        guard let section = bars.first(where: { $0.value.contains(point) })?.key else { return nil }
        let rows = saved(section)
        for (index, row) in rows.enumerated() {
            guard let center = center(index, count: rows.count, in: section) else { continue }
            if abs(point.x - center.x) <= MenuBarArrangeGrid.step.width / 2, abs(point.y - center.y) <= MenuBarArrangeGrid.step.height / 2 { return (row, section, index) }
        }
        return nil
    }

    // MARK: Parts

    /// Anything in Visible that wears the lock.
    private var hasLocks: Bool {
        lead(.visible) > 0 || saved(.visible).contains { service.limit(for: $0) != nil }
    }

    /// The icon being dragged cannot go to this section.
    private func isClosed(_ section: MenuBarSection) -> Bool {
        guard let drag, !drag.isLanding else { return false }
        return service.refusal(drag.id, into: section) != nil
    }

    private func subtitle(_ section: MenuBarSection) -> String {
        switch section {
        case .visible: return "Always in your menu bar"
        case .hidden: return service.controlStaysAtEnd ? "Click Portside's icon to see these" : "Shown when you open the menu bar"
        case .alwaysHidden:
            return service.controlStaysAtEnd || !service.hidesByMembership ? "Option-click Portside's icon" : "Double-click the menu bar"
        }
    }

    private func header(_ section: MenuBarSection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(section.title).font(.system(size: 12, weight: .semibold))
            Text(subtitle(section)).helperStyle().lineLimit(1)
            Spacer()
            if section == .visible, hasLocks {
                key("Can't be hidden") { MenuBarLockBadge() }
            } else if section != .visible, section == warned {
                key(MenuBarBarCaption.warning) { MenuBarWarningBadge() }
            }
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

    /// The first section with a warning badge, which explains it for both.
    private var warned: MenuBarSection? {
        [.hidden, .alwaysHidden].first { shown($0).contains(where: service.wontOpenHidden) }
    }

    /// What a badge in the row below means.
    private func key(_ text: String, @ViewBuilder badge: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            badge().alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            Text(text).helperStyle()
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func bar(_ section: MenuBarSection) -> some View {
        let rows = shown(section)
        let grid = grid(section)
        let lead = lead(section)
        let isTarget = drag.map { $0.section == section && !$0.isOutside && !$0.isLanding } ?? false
        let isClosed = isClosed(section)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack(alignment: .topLeading) {
            Color.clear
            if lead > 0 {
                controlIcon.position(grid.center(0, count: rows.count + lead))
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                MenuBarArrangeTile(row: row, section: section, service: service, isHovered: hovered == row.id && drag == nil) { inside in
                    if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
                }
                // The gap it left, or the one it would fill.
                .opacity(drag?.id == row.id ? 0 : 1)
                .position(grid.center(index + lead, count: rows.count + lead))
                .transition(.opacity)
            }
        }
        .opacity(isClosed ? 0.25 : 1)
        .frame(maxWidth: .infinity)
        .frame(height: grid.height(rows.count + lead))
        .padding(Self.inset)
        .background {
            if section == .visible {
                PreviewDesktop().clipShape(shape)
            } else {
                shape.fill(Color.primary.opacity(0.06))
            }
        }
        .overlay { shape.fill(Color.primary.opacity(isTarget ? 0.07 : 0)).allowsHitTesting(false) }
        .overlay {
            if isClosed, let title = service.rows.first(where: { $0.id == drag?.id })?.slot.item.displayTitle {
                Label("\(title) can't be hidden", systemImage: "lock.fill")
                    .font(.system(size: 11, weight: .medium))
                    .allowsHitTesting(false)
            } else if rows.isEmpty, lead == 0 {
                Text("Drag icons here").helperStyle()
            }
        }
        .background(GeometryReader { Color.clear.preference(key: BarFrames.self, value: [section: $0.frame(in: .named(Self.space))]) })
        .contentShape(Rectangle())
    }

    /// The icon that opens the others, where macOS shows it.
    @ViewBuilder private var controlIcon: some View {
        if let image = look.controlArtwork(hidden: true, description: "Portside's icon") {
            Image(nsImage: image)
                .renderingMode(image.isTemplate ? .template : .original)
                .frame(width: 22, height: 22)
                .overlay(alignment: .bottomTrailing) { MenuBarLockBadge().offset(x: 4, y: 3) }
                .frame(width: MenuBarArrangeGrid.tile.width, height: MenuBarArrangeGrid.tile.height)
                .contentShape(Rectangle())
                .help(MenuBarSystemExtra.controlStaysNote)
                .accessibilityLabel(MenuBarSystemExtra.controlStaysNote)
        }
    }

    /// The dragged icon under the pointer, or the name of a hovered one.
    @ViewBuilder private var floating: some View {
        if let drag, let row = service.rows.first(where: { $0.id == drag.id }) {
            MenuBarArrangeIcon(row: row)
                .frame(width: 22, height: 22)
                .overlay(alignment: .bottomTrailing) {
                    // The moment it is over a hidden section, before the drop.
                    if drag.section != .visible, !drag.isOutside, service.wontOpenHidden(row) { MenuBarWarningBadge().offset(x: 4, y: 3) }
                }
                .shadow(color: .black.opacity(drag.isLanding ? 0 : 0.35), radius: 6, y: 3)
                .scaleEffect(drag.isLanding ? 1 : 1.15)
                .position(x: drag.point.x + drag.grab.width, y: drag.point.y + drag.grab.height)
                .animation(drag.isLanding ? motion : nil, value: drag.point)
                .allowsHitTesting(false)
        } else if let hovered, let (row, section, index) = place(of: hovered), let bar = bars[section], let center = center(index, count: saved(section).count, in: section) {
            let limit = section == .visible ? service.limit(for: row)?.label : service.wontOpenHidden(row) ? MenuBarBarCaption.warning : nil
            HStack(spacing: 5) {
                Text(row.slot.item.displayTitle).font(.system(size: 11, weight: .medium))
                if let limit { Text(limit).font(.system(size: 11)).opacity(0.7) }
            }
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .modifier(PortsideLabelSurface(cornerRadius: 9))
                .position(x: min(max(center.x, limit == nil ? 70 : 120), bar.maxX - (limit == nil ? 70 : 120)), y: center.y - 27)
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

    private var symbol: String? {
        let item = row.slot.item
        if MenuBarSystemExtra.isTimeMachine(item) { return MenuBarSystemExtra.timeMachineSymbol }
        if MenuBarSystemExtra.isGameOverlay(item) { return "gamecontroller.fill" }
        return item.menuBarIcon == nil ? MenuBarSystemExtra.symbol(for: item.ownerBundleID) : nil
    }

    var body: some View {
        if symbol == nil, let image = row.slot.item.menuBarIcon {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: symbol ?? "square.dashed")
                .resizable().scaledToFit().foregroundStyle(.primary).padding(2)
        }
    }
}

/// Marks an icon that cannot go into a hidden section.
struct MenuBarLockBadge: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 6.5, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 12, height: 12)
            .background(Circle().fill(Color(white: 0.16)))
            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
    }
}

/// Marks an icon that can be hidden, but will not open until it is Visible.
struct MenuBarWarningBadge: View {
    static let symbol = "exclamationmark.circle.fill"

    var body: some View {
        Image(systemName: Self.symbol)
            .resizable()
            .symbolRenderingMode(.palette)
            .foregroundStyle(.black, .yellow)
            .frame(width: 12, height: 12)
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
    private var note: String? { stays ?? service.menuBarOnlyNote(for: row) }

    private var limit: MenuBarLayoutService.Limit? { section == .visible ? service.limit(for: row) : nil }
    private var stays: String? { row.blockedReason ?? (section == .visible ? service.refusal(row.id, into: .hidden) : nil) }

    private func move(_ target: MenuBarSection) { Task { await service.drop(row.id, into: target) } }

    var body: some View {
        MenuBarArrangeIcon(row: row)
            .frame(width: 22, height: 22)
            .overlay(alignment: .bottomTrailing) {
                if limit != nil {
                    MenuBarLockBadge().offset(x: 4, y: 3)
                } else if section != .visible, service.wontOpenHidden(row) {
                    MenuBarWarningBadge().offset(x: 4, y: 3)
                }
            }
            .frame(width: MenuBarArrangeGrid.tile.width, height: MenuBarArrangeGrid.tile.height)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(isHovered ? 0.13 : 0)))
            .opacity(row.isOffScreen ? 0.45 : 1)
            .contentShape(Rectangle())
            .onHover(perform: onHover)
            .help(note ?? "")
            .contextMenu {
                if let note { Text(note) }
                if row.blockedReason == nil {
                    ForEach(MenuBarSection.allCases.filter { $0 != section && service.refusal(row.id, into: $0) == nil }) { target in
                        Button("Move to \(target.title)") { move(target) }.disabled(service.isBusy)
                    }
                }
                if row.slot.item.ownerBundleID?.lowercased().hasPrefix("com.apple.") == true {
                    Button("Menu Bar Settings…") { NSWorkspace.shared.open(MenuBarSystemExtra.settingsURL) }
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
            .accessibilityLabel(title + (stays.map { ". \($0)" } ?? (section != .visible && service.wontOpenHidden(row) ? ". \(MenuBarBarCaption.advice)" : "")))
            .accessibilityAction(named: "Move left") { Task { await service.nudge(row.id, by: -1) } }
            .accessibilityAction(named: "Move right") { Task { await service.nudge(row.id, by: 1) } }
            .accessibilityAction(named: "Move to Visible") { move(.visible) }
            .accessibilityAction(named: "Move to Hidden") { move(.hidden) }
            .accessibilityAction(named: "Move to Always Hidden") { move(.alwaysHidden) }
    }
}
