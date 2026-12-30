import AppKit
import Observation
import PatanCore
import SwiftUI

/// メニューバーの背面に敷くガラス。左端（内側）だけが丸く見え、開閉に合わせて伸び縮みする。
@Observable final class GlassEdge {
    fileprivate(set) var width: CGFloat = 0
    fileprivate(set) var style = Config.Glass.clear
    /// 入りきらないときに見せている範囲
    fileprivate(set) var page: Page?
    /// スクロールしても動かない、右側の部分の幅
    fileprivate(set) var fixedWidth: CGFloat = 0

    /// メニューバーの明暗。文字の白黒は壁紙に応じて決まり、システムのライト・ダークとは違うことがある。
    /// ガラスをこれに合わせないと、明るいガラスに白い文字が載って読めなくなる
    @ObservationIgnored var appearance: NSAppearance? {
        didSet { panels.forEach { $0.appearance = appearance } }
    }
    @ObservationIgnored private var panels: [NSPanel] = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        let rebuild: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        observers = [
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: rebuild),
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: rebuild),
        ]
    }

    /// - Parameter width: 項目が並ぶ幅。わからない間は nil
    func update(width: CGFloat?, style: Config.Glass, page: Page? = nil, fixedWidth: CGFloat = 0) {
        let needsRebuild = (self.style == .off) != (style == .off) || (panels.isEmpty && width != nil)
        self.style = style
        self.page = page
        self.fixedWidth = fixedWidth
        if let width { self.width = width }
        if needsRebuild { rebuild() }
    }

    private func rebuild() {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        guard style != .off, width > 0 else { return }
        for screen in NSScreen.screens {
            let height = screen.frame.maxY - screen.visibleFrame.maxY
            // メニューバーを自動的に隠す設定では、背面のガラスだけが残ってしまうので出さない
            guard height > 0 else { continue }
            // ノッチがある画面では、項目はその右側にだけ並ぶ
            let available = screen.auxiliaryTopRightArea?.width ?? screen.frame.width
            panels.append(makePanel(frame: NSRect(
                x: screen.frame.maxX - available, y: screen.frame.maxY - height, width: available, height: height)))
        }
    }

    private func makePanel(frame: NSRect) -> NSPanel {
        let panel = GlassPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // メニューバーのすぐ後ろ。項目はガラスの上に描かれる
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
        panel.appearance = appearance
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenNone, .ignoresCycle]
        let view = NSHostingView(rootView: GlassEdgeView(edge: self))
        view.sizingOptions = []
        view.safeAreaRegions = []
        panel.contentView = view
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        return panel
    }
}

private final class GlassPanel: NSPanel {
    /// AppKit はウインドウをメニューバーの下へずらそうとするので、指定した位置のままにする。
    override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect { frameRect }
}

struct GlassEdgeView: View {
    let edge: GlassEdge

    /// 丸い端とアイコンが重ならないよう、項目より外側へ広げる幅
    static let padding: CGFloat = 8
    /// 右端の丸みは画面の外へ出して見せない
    private static let overhang: CGFloat = 40

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .frame(width: min(edge.width + Self.padding, proxy.size.width) + Self.overhang)
                .glassEffect(edge.style == .regular ? .regular : .clear, in: .capsule)
                .overlay(alignment: .bottomTrailing) { scrollIndicator }
                .padding(.vertical, 2)
                .frame(width: proxy.size.width, alignment: .trailing)
                .offset(x: Self.overhang)
        }
        .clipped()
        // macOS が項目をずらす動きに合わせ、最後にわずかに弾ませる
        .animation(.spring(duration: 0.35, bounce: 0.2), value: edge.width)
        .animation(.spring(duration: 0.35, bounce: 0.2), value: edge.page)
    }

    /// 全体のどこを見せているかを、項目の下の細い線で示す。
    @ViewBuilder private var scrollIndicator: some View {
        let length = edge.width - edge.fixedWidth
        if let page = edge.page, !page.isComplete, length > 0 {
            let unit = length / CGFloat(page.total)
            Capsule()
                .fill(.primary.opacity(0.75))
                .frame(width: unit * CGFloat(page.range.count), height: 2)
                .padding(.leading, unit * CGFloat(page.range.lowerBound))
                .frame(width: length, alignment: .leading)
                .padding(.trailing, edge.fixedWidth + Self.overhang)
                .padding(.bottom, 1)
        }
    }
}
