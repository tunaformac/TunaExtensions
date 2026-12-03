import AppKit

@MainActor
enum PasswordStoreNotice {
    private static var current: NSPanel?
    private static var dismissal: Task<Void, Never>?

    static func show(_ message: String) {
        guard NSApp?.isRunning == true,
              let screen = NSScreen.main?.visibleFrame else { return }
        dismissal?.cancel()
        current?.orderOut(nil)

        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.preferredMaxLayoutWidth = min(360, screen.width - 64)
        label.frame = NSRect(origin: NSPoint(x: 18, y: 12), size: label.fittingSize)
        let size = NSSize(width: label.frame.width + 36, height: label.frame.height + 24)

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        background.addSubview(label)

        let panel = NoticePanel(
            contentRect: background.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = background
        panel.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.minY + 96))
        panel.orderFrontRegardless()
        current = panel
        dismissal = Task { [weak panel] in
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                return
            }
            guard let panel, current === panel else { return }
            panel.orderOut(nil)
            current = nil
            dismissal = nil
        }
    }

    private final class NoticePanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
