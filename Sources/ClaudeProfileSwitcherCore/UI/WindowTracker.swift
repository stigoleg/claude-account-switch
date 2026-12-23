import SwiftUI

/// Tells when the window it is in opens and closes. SwiftUI keeps the views of
/// a closed window, so `onAppear` and `onDisappear` can't be used for that.
struct WindowTracker: NSViewRepresentable {
    let onChange: @MainActor (_ isOpen: Bool) -> Void

    func makeNSView(context: Context) -> TrackerView { TrackerView(onChange: onChange) }
    func updateNSView(_ view: TrackerView, context: Context) {}

    final class TrackerView: NSView {
        private let onChange: @MainActor (Bool) -> Void
        private var isOpen = false

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let newWindow else { return }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
                center.addObserver(self, selector: #selector(windowShown), name: name, object: newWindow)
            }
            center.addObserver(
                self, selector: #selector(windowCloses), name: NSWindow.willCloseNotification, object: newWindow)
        }

        /// A hidden app's windows are not visible either, but still open.
        @objc private func windowShown(_ notification: Notification) {
            if window?.isVisible == true { update(true) }
        }

        @objc private func windowCloses(_ notification: Notification) { update(false) }

        private func update(_ open: Bool) {
            guard open != isOpen else { return }
            isOpen = open
            onChange(open)
        }
    }
}
