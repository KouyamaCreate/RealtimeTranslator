import AppKit
import SwiftUI

@MainActor
final class CaptionPanelController {
    private var panel: FloatingCaptionPanel?

    func bind(model: AppModel) {
        guard panel == nil else {
            return
        }

        let contentView = CaptionPanelView(model: model)
        let hostingView = NSHostingView(rootView: contentView)

        let initialFrame = Self.defaultPanelFrame()
        let panel = FloatingCaptionPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isMovableByWindowBackground = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = hostingView
        panel.setFrame(initialFrame, display: true)
        self.panel = panel
    }

    func show(opacity: Double) {
        panel?.alphaValue = opacity
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func setOpacity(_ value: Double) {
        panel?.alphaValue = value
    }

    private static func defaultPanelFrame() -> NSRect {
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(540.0, visibleFrame.width * 0.36)
        let height = min(320.0, visibleFrame.height * 0.34)
        return NSRect(
            x: visibleFrame.maxX - width - 32,
            y: visibleFrame.maxY - height - 42,
            width: width,
            height: height
        )
    }
}

final class FloatingCaptionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
