#if os(macOS)
import AppKit
import SwiftUI

// A role identifies the content, independent of the working copy, language and window title.
@MainActor private final class OperationWindowPlacement: NSObject {
    static let shared = OperationWindowPlacement()
    weak var lastWindow: NSWindow?
    private let keys = NSMapTable<NSWindow, NSString>.weakToStrongObjects()

    override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: nil)
    }

    @objc private func changed(_ note: Notification) {
        guard let window = note.object as? NSWindow, window.isVisible, !window.inLiveResize else { return }
        save(window)
    }

    @objc private func closing(_ note: Notification) {
        if let window = note.object as? NSWindow { finish(window) }
    }

    func finish(_ window: NSWindow) {
        save(window)
        keys.removeObject(forKey: window)
    }

    private func save(_ window: NSWindow) {
        guard let key = keys.object(forKey: window), window.styleMask.contains(.resizable),
              !window.styleMask.contains(.fullScreen), !window.isMiniaturized,
              !window.frame.isEmpty, NSScreen.screens.contains(where: { $0.visibleFrame.contains(window.frame) })
        else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: key as String)
    }

    func track(_ window: NSWindow, role: String) {
        guard window.styleMask.contains(.resizable), keys.object(forKey: window) == nil else { return }
        let key = "MSvn.WindowFrame." + role
        defer { keys.setObject(key as NSString, forKey: window) }
        guard !window.styleMask.contains(.fullScreen), let value = UserDefaults.standard.string(forKey: key) else { return }
        var rect = NSRectFromString(value)
        guard !rect.isEmpty, rect.width.isFinite, rect.height.isFinite else { return }
        let minimum = window.minSize
        rect.size.width = max(rect.width, minimum.width)
        rect.size.height = max(rect.height, minimum.height)
        if window.isSheet {
            // AppKit keeps a sheet attached to its parent.
            rect.origin = NSPoint(x: window.frame.midX - rect.width / 2, y: window.frame.maxY - rect.height)
        }
        guard NSScreen.screens.contains(where: { $0.visibleFrame.contains(rect) }) else { return }
        window.setFrame(rect, display: window.isVisible)
    }
}

extension NSWindow {
    func rememberFrame(as role: String) {
        OperationWindowPlacement.shared.track(self, role: role)
    }

    func finishRememberingFrame() {
        OperationWindowPlacement.shared.finish(self)
    }

    func placeOperationWindow() {
        let placement = OperationWindowPlacement.shared
        defer { placement.lastWindow = self }
        let lastWindow = placement.lastWindow
        let previous = lastWindow?.isVisible == true ? lastWindow : NSApp.windows.first {
            $0 !== self && $0.isVisible && ($0 is CheckoutPanel || $0 is WorkingCopyOperationPanel
                || $0 is SVNRepositoryPanel || $0 is SVNMetadataPanel || $0 is SVNToolsPanel)
        }
        guard let previous, let screen = previous.screen ?? NSScreen.main else {
            center()
            return
        }
        var proposedFrame = frame
        proposedFrame.origin = NSPoint(x: previous.frame.minX + 24, y: previous.frame.maxY - frame.height - 24)
        let visible = screen.visibleFrame
        proposedFrame.origin.x = max(visible.minX, min(proposedFrame.minX, visible.maxX - frame.width))
        proposedFrame.origin.y = min(visible.maxY - frame.height, max(proposedFrame.minY, visible.minY))
        setFrame(constrainFrameRect(proposedFrame, to: screen), display: false)
    }
}

struct WindowFrameAnchor: NSViewRepresentable {
    let role: String

    func makeNSView(context: Context) -> NSView { Anchor(role: role) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Anchor: NSView {
        let role: String
        init(role: String) {
            self.role = role
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // SwiftUI applies its initial scene placement after attaching the content.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                window?.rememberFrame(as: role)
            }
        }
    }
}
#endif
