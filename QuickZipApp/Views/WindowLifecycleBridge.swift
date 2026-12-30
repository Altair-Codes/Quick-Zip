import AppKit
import SwiftUI

/// Attaches a non-intrusive `NSWindowDelegate` proxy to intercept close on windows owning an active task
/// and pause/resume visual progress updates during window miniaturization.
struct WindowLifecycleBridge: NSViewRepresentable {
    let windowID: UUID
    let onWindowClosing: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(windowID: windowID, onWindowClosing: onWindowClosing)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.attach(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        let windowID: UUID
        let onWindowClosing: @MainActor () -> Void
        private weak var attachedWindow: NSWindow?
        private weak var originalDelegate: NSWindowDelegate?
        private var allowingForcedClose = false

        init(windowID: UUID, onWindowClosing: @escaping @MainActor () -> Void) {
            self.windowID = windowID
            self.onWindowClosing = onWindowClosing
        }

        func attach(to window: NSWindow) {
            guard attachedWindow !== window else { return }
            attachedWindow = window
            if window.delegate !== self {
                originalDelegate = window.delegate
                window.delegate = self
            }
            window.minSize = NSSize(width: 720, height: 460)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if allowingForcedClose {
                return true
            }
            let coordinator = GlobalArchiveTaskCoordinator.shared
            guard coordinator.isWindowOwningActiveTask(windowID) else {
                return originalDelegate?.windowShouldClose?(sender) ?? true
            }

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.text("close_guard.title")
            alert.informativeText = L10n.text("close_guard.message")
            alert.addButton(withTitle: L10n.text("close_guard.cancel_and_close"))
            alert.addButton(withTitle: L10n.text("close_guard.keep_open"))

            alert.beginSheetModal(for: sender) { [weak self, weak sender] response in
                guard let self, let sender else { return }
                if response == .alertFirstButtonReturn {
                    let coordinator = self
                    let targetWindow = sender
                    Task { @MainActor in
                        GlobalArchiveTaskCoordinator.shared.cancelTaskAndNotifyOnFinish(ownerWindowID: coordinator.windowID) {
                            coordinator.allowingForcedClose = true
                            targetWindow.performClose(nil)
                        }
                    }
                }
            }
            return false
        }

        func windowDidMiniaturize(_ notification: Notification) {
            GlobalArchiveTaskCoordinator.shared.setVisualUpdatesPaused(true, for: windowID)
            originalDelegate?.windowDidMiniaturize?(notification)
        }

        func windowDidDeminiaturize(_ notification: Notification) {
            GlobalArchiveTaskCoordinator.shared.setVisualUpdatesPaused(false, for: windowID)
            originalDelegate?.windowDidDeminiaturize?(notification)
        }

        func windowWillClose(_ notification: Notification) {
            onWindowClosing()
            originalDelegate?.windowWillClose?(notification)
        }
    }
}
