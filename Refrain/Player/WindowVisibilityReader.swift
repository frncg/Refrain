import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Whether the window is on screen, set by windows that can be hidden (the menu bar player's,
    /// and the player window when minimized or covered). Animations and the audio tap pause while it's false.
    @Entry var isWindowVisible = true
}

/// Uses the system audio tap (`SystemAudioLevels`) while the view is in a visible window.
struct SystemAudioWhileVisible: ViewModifier {
    @Environment(\.isWindowVisible) private var isWindowVisible
    @State private var appeared = false
    @State private var running = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                appeared = true
                update(visible: isWindowVisible)
            }
            .onDisappear {
                appeared = false
                update(visible: isWindowVisible)
            }
            .onChange(of: isWindowVisible) { _, visible in update(visible: visible) }
    }

    private func update(visible: Bool) {
        let wanted = appeared && visible
        guard wanted != running else { return }
        running = wanted
        if wanted { SystemAudioLevels.shared.start() } else { SystemAudioLevels.shared.stop() }
    }
}

extension View {
    func usesSystemAudioWhileVisible() -> some View {
        modifier(SystemAudioWhileVisible())
    }
}

/// Reports whether the hosting window is on screen. A menu bar window is hidden, not
/// destroyed, when it closes, so its views' `onDisappear` isn't reliable.
struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = { isVisible = $0 }
        return view
    }

    func updateNSView(_ view: VisibilityView, context: Context) {
        view.onChange = { isVisible = $0 }
    }

    final class VisibilityView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var lastReported: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let window {
                let names: [Notification.Name] = [
                    NSWindow.didChangeOcclusionStateNotification,
                    NSWindow.didBecomeKeyNotification,
                    NSWindow.didResignKeyNotification,
                ]
                observers = names.map { name in
                    NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.report() }
                    }
                }
            }
            report()
        }

        private func report() {
            let visible = window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
            guard visible != lastReported else { return }
            lastReported = visible
            // Deferred: this can run while SwiftUI is updating the view.
            DispatchQueue.main.async { [onChange] in onChange?(visible) }
        }
    }
}
