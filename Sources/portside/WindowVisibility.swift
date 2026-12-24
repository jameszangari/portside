import AppKit
import SwiftUI

/// Whether any window showing a view is on screen, so work that only feeds
/// that view can wait. Main thread only.
final class WindowVisibility {
    /// Called when the first window appears.
    var onAppear: (() -> Void)?
    private var visible = Set<ObjectIdentifier>()

    var isVisible: Bool { !visible.isEmpty }

    func set(_ on: Bool, for source: AnyObject) {
        let before = isVisible
        if on { visible.insert(ObjectIdentifier(source)) } else { visible.remove(ObjectIdentifier(source)) }
        if isVisible, !before { onAppear?() }
    }
}

extension View {
    /// Reports this view's window to `visibility`. Draws nothing.
    func reportsWindow(to visibility: WindowVisibility) -> some View {
        background(WindowVisibilityProbe(visibility: visibility).frame(width: 0, height: 0).accessibilityHidden(true))
    }
}

private struct WindowVisibilityProbe: NSViewRepresentable {
    let visibility: WindowVisibility

    func makeNSView(context: Context) -> WindowVisibilityView { WindowVisibilityView(visibility) }
    func updateNSView(_ view: WindowVisibilityView, context: Context) {}
    static func dismantleNSView(_ view: WindowVisibilityView, coordinator: ()) { view.stop() }
}

final class WindowVisibilityView: NSView {
    private let visibility: WindowVisibility
    private var observer: NSObjectProtocol?

    init(_ visibility: WindowVisibility) {
        self.visibility = visibility
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { stop() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard let window else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in self?.report() }
        report()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        visibility.set(false, for: self)
    }

    private func report() {
        visibility.set(window?.occlusionState.contains(.visible) == true, for: self)
    }
}
