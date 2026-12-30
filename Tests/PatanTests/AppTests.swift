import AppKit
import Carbon.HIToolbox
import PatanBridge
import PatanCore
import SwiftUI
import Testing
@testable import Patan

@Suite(.serialized) struct AppTests {
    /// macOS の更新で非公開 API が変わったら、ここで気づけるようにする。
    @Test func restrictionAPIExists() {
        #expect(PTNRestrictionIsAvailable())
    }

    @Test func hotkeyCallbackReachesHandler() throws {
        _ = NSApplication.shared
        let center = HotkeyCenter()
        defer { center.unregisterAll() }
        var fired = 0
        // 普段使われない組み合わせで登録する
        let hotkey = try #require(Hotkey("cmd+ctrl+option+shift+f11"))
        try #require(center.register(hotkey) { fired += 1 })

        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        var id = EventHotKeyID(signature: 0x5041_544E, id: 1)
        SetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size, &id)
        SendEventToEventTarget(event, GetApplicationEventTarget())
        #expect(fired == 1)
    }

    /// 境目の位置はアイコンのウインドウから、ガラスの高さは画面から求めている。
    @Test func statusItemAndGlassSitInMenuBar() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        let item = NSStatusBar.system.statusItem(withLength: 24)
        defer { NSStatusBar.system.removeStatusItem(item) }
        item.button?.title = "P"
        let glass = GlassEdge()
        glass.update(width: 200, style: .clear)
        defer { glass.update(width: 200, style: .off) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))

        let frame = try #require(item.button?.window?.frame)
        #expect(frame.width > 0)
        #expect(NSScreen.screens.contains { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) })

        let barHeight = screen.frame.maxY - screen.visibleFrame.maxY
        guard barHeight > 0 else { return }
        let panel = try #require(NSApp.windows.first {
            $0.isVisible && $0.level.rawValue == NSWindow.Level.mainMenu.rawValue - 1
        })
        #expect(panel.frame.maxY == panel.screen?.frame.maxY)
        #expect(panel.frame.height == barHeight)
        #expect(panel.ignoresMouseEvents)
    }

    /// PATAN_SNAPSHOT_DIR を指定すると、設定画面の PNG を書き出す。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PATAN_SNAPSHOT_DIR"] != nil))
    func writesSnapshots() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["PATAN_SNAPSHOT_DIR"]))
        func item(_ bundle: String, _ name: String, system: String? = nil) -> MenuBarItem {
            MenuBarItem(id: name, bundleID: bundle, systemID: system.map { MenuBarItem.systemPrefix + $0 }, name: name,
                        frame: .zero)
        }
        let agent = "com.apple.MenuBarAgent"
        let items = [
            item("com.apple.Safari", "Safari"), item("com.apple.Music", "ミュージック"),
            item(agent, "Bluetooth", system: "bluetooth"),
            MenuBarItem(id: MenuBarController.boundaryID, bundleID: nil, name: "Patan", frame: .zero),
            item(agent, "Wi-Fi", system: "wifi"), item(agent, "コントロールセンター", system: "controlcenter"),
            item(agent, "時計", system: "clock"),
        ]
        let edge = GlassEdge()
        edge.update(
            width: 300, style: .clear, page: Page(widths: Array(repeating: 30, count: 12), capacity: 180, offset: 2),
            fixedWidth: 120)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = name == .aqua ? "light" : "dark"
            for style in [Config.Glass.clear, .regular] {
                edge.update(width: 300, style: style, page: edge.page, fixedWidth: 120)
                let bar = NSHostingView(rootView: GlassEdgeView(edge: edge)
                    .overlay(alignment: .trailing) { Text("Wi-Fi  12:34").padding(.trailing, 12) }
                    .frame(width: 400, height: 30)
                    .background(name == .aqua ? Color(red: 0.8, green: 0.88, blue: 0.95) : .indigo))
                try write(bar, to: directory.appendingPathComponent("bar-\(style)-\(suffix).png"), appearance: name, isOnScreen: true)
            }
        }
        edge.update(width: 300, style: .off)

        for (name, trusted) in [("settings", true), ("permission", false)] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let view = NSHostingView(rootView: SettingsView(
                    items: items, overflowing: ["Safari"], isTrusted: trusted, isMoving: false, config: Config())
                    .background(Color(nsColor: .windowBackgroundColor)))
                let suffix = appearance == .aqua ? "light" : "dark"
                try write(view, to: directory.appendingPathComponent("\(name)-\(suffix).png"), appearance: appearance)
            }
        }
    }

    /// - Parameter isOnScreen: 画面に出してから撮る。ガラスは画面に出ている間しか描かれない
    private func write(
        _ view: NSView, to url: URL, appearance: NSAppearance.Name, isOnScreen: Bool = false
    ) throws {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 200, y: 200), size: view.fittingSize),
            styleMask: isOnScreen ? [.borderless] : [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        if isOnScreen { window.orderFrontRegardless() }
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        let bitmap: NSBitmapImageRep
        if isOnScreen {
            bitmap = NSBitmapImageRep(cgImage: try #require(capture(window)))
        } else {
            bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }

    /// 自分のウインドウだけを撮る。画面収録の許可は要らない。
    private func capture(_ window: NSWindow) -> CGImage? {
        typealias Function = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
        var ids: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: window.windowNumber)]
        guard let array = CFArrayCreate(nil, &ids, 1, nil) else { return nil }
        return unsafeBitCast(symbol, to: Function.self)(.null, array, 1)?.takeRetainedValue()
    }
}
