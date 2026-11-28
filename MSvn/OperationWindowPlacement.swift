#if os(macOS)
import AppKit

private enum OperationWindowPlacement {
    static weak var lastWindow: NSWindow?
}

extension NSWindow {
    func placeOperationWindow() {
        defer { OperationWindowPlacement.lastWindow = self }
        let lastWindow = OperationWindowPlacement.lastWindow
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
        setFrame(constrainFrameRect(proposedFrame, to: screen), display: false)
    }
}
#endif
