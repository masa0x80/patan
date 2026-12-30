import AppKit
import SwiftUI

/// 失敗などを知らせる小さな表示。
final class HUD {
    /// 影が切れないよう、ウインドウの周囲に設ける透明な余白
    private static let margin: CGFloat = 40
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func show(_ message: String, isError: Bool = false) {
        dismissal?.cancel()
        panel?.orderOut(nil)

        let view = NSHostingView(rootView: HUDView(message: message, isError: isError).padding(Self.margin))
        let size = view.fittingSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = view
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? .main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 80 - Self.margin))
        }
        panel.orderFrontRegardless()
        self.panel = panel

        dismissal = Task {
            try? await Task.sleep(for: .seconds(isError ? 4 : 2))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }
}

private struct HUDView: View {
    let message: String
    let isError: Bool

    var body: some View {
        Label(message, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .lineLimit(2)
            .foregroundStyle(isError ? Color.red : Color.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .fixedSize()
            .glassEffect(.regular, in: .capsule)
            .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
    }
}
