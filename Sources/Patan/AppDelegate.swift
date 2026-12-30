import AppKit
import Observation
import PatanCore
import ServiceManagement
import SwiftUI

/// 設定画面が見る、アプリ全体の状態。
@Observable final class AppState {
    var config = Config()
    var isTrusted = MenuBarReader.isTrusted
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let paths = AppPaths.standard
    private let state = AppState()
    private let hud = HUD()
    private let hotkeys = HotkeyCenter()
    private let glass = GlassEdge()
    private lazy var statusItem = NSStatusBar.system.statusItem(withLength: 24)
    private lazy var controller = MenuBarController(statusItem: statusItem, paths: paths)
    private var window: NSWindow?
    private var appearanceObservation: NSKeyValueObservation?

    func applicationDidFinishLaunching(_: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)
            return
        }
        setUpStatusItem()
        loadConfig()
        controller.notify = { [hud] in hud.show($0, isError: $1) }
        controller.onChange = { [weak self] in self?.updateAppearance() }
        controller.maxWidth = { [state] in state.config.maxWidth.map { CGFloat($0) } }
        controller.autoCollapseSeconds = { [state] in state.config.autoCollapseSeconds }
        controller.isSettingsOpen = { [weak self] in self?.window?.isVisible ?? false }
        controller.start()
        updateAppearance()
        warnAboutOtherManagers()
        Task {
            if MenuBarReader.isTrusted {
                // 起動直後は自分のアイコンの位置が決まっていない
                try? await Task.sleep(for: .seconds(1.5))
                await controller.collapse(quietly: true)
            } else {
                MenuBarReader.requestTrust()
                while !MenuBarReader.isTrusted { try? await Task.sleep(for: .seconds(2)) }
                state.isTrusted = true
                controller.refresh()
            }
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showSettings()
        return false
    }

    /// 同じ仕組みを使うアプリが動いていると、互いに隠したものを戻せない。
    private func warnAboutOtherManagers() {
        let others = ["com.stonerl.Thaw", "com.jordanbaird.Ice", "com.surteesstudios.Bartender", "com.dwarvesv.minimalbar"]
        guard let app = others.lazy.flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:)).first
        else { return }
        hud.show("\(app.localizedName ?? "他のメニューバー管理アプリ") を終了してから使ってください", isError: true)
    }

    // MARK: - 設定

    private func loadConfig() {
        do {
            if let text = try configText() {
                state.config = try ConfigFile.parse(text)
            } else {
                try saveConfig()
            }
        } catch {
            hud.show("設定ファイルを読み込めません: \(error.localizedDescription)", isError: true)
        }
        registerHotkey()
    }

    private func changeConfig(_ change: (inout Config) -> Void) {
        change(&state.config)
        do {
            try saveConfig()
        } catch {
            hud.show("設定を保存できません: \(error.localizedDescription)", isError: true)
        }
        registerHotkey()
        updateAppearance()
    }

    private func configText() throws -> String? {
        guard FileManager.default.fileExists(atPath: paths.configFile.path) else { return nil }
        return try String(contentsOf: paths.configFile, encoding: .utf8)
    }

    /// 手で書いたコメントを残すため、いまの内容を読んで必要な行だけを書き換える。
    private func saveConfig() throws {
        try Data(ConfigFile.updating(configText(), with: state.config).utf8).writeFollowingLink(to: paths.configFile)
    }

    private func registerHotkey() {
        hotkeys.unregisterAll()
        guard let text = state.config.hotkey else { return }
        guard let hotkey = Hotkey(text), hotkeys.register(hotkey, handler: { [weak self] in self?.controller.toggle() })
        else { return hud.show("ホットキー「\(text)」を登録できません", isError: true) }
    }

    // MARK: - 表示

    private func updateAppearance() {
        glass.update(
            width: controller.width, style: state.config.glass,
            page: controller.previewPage ?? controller.page, fixedWidth: controller.collapsedWidth)
        let isCollapsed = controller.isCollapsed
        statusItem.button?.image = NSImage(
            systemSymbolName: isCollapsed ? "chevron.left" : "chevron.right",
            accessibilityDescription: isCollapsed ? "メニューバーを開く" : "メニューバーをたたむ")
    }

    private func setUpStatusItem() {
        statusItem.autosaveName = "Patan"
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // メニューバーのボタンは、文字の白黒と同じ明暗になる
        appearanceObservation = button.observe(\.effectiveAppearance, options: .initial) { [weak self] _, _ in
            Task { @MainActor in self?.matchMenuBarAppearance() }
        }
    }

    private func matchMenuBarAppearance() {
        let isDark = statusItem.button?.effectiveAppearance.isDark ?? false
        glass.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            controller.toggle()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: controller.isCollapsed ? "すべて表示" : "たたむ", action: #selector(toggle), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "並び順と設定…", action: #selector(showSettings), keyEquivalent: "")
        let login = menu.addItem(withTitle: "ログイン時に起動", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        // menu を設定している間だけ、クリックでメニューが開く
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    func menuDidClose(_: NSMenu) {
        // 選んだ項目の処理が終わってから外す
        Task { statusItem.menu = nil }
    }

    @objc private func toggle() { controller.toggle() }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            hud.show("ログイン項目を変更できません: \(error.localizedDescription)", isError: true)
        }
    }

    @objc private func showSettings() {
        state.isTrusted = MenuBarReader.isTrusted
        // 隠れている項目も並べ替えられるよう、開いておく
        Task { await controller.prepareSettings() }
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsScreen(
                state: state, controller: controller,
                suspendHotkey: { [weak self] in
                    if $0 { self?.hotkeys.unregisterAll() } else { self?.registerHotkey() }
                },
                changeConfig: { [weak self] in self?.changeConfig($0) })))
            window.title = "Patan"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

extension NSAppearance {
    var isDark: Bool {
        // メニューバーのボタンは vibrant の名前を返すことがある
        [.darkAqua, .vibrantDark].contains(bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]))
    }
}

private struct SettingsScreen: View {
    let state: AppState
    let controller: MenuBarController
    let suspendHotkey: (Bool) -> Void
    let changeConfig: ((inout Config) -> Void) -> Void

    var body: some View {
        SettingsView(
            items: controller.items, overflowing: controller.overflowing, isTrusted: state.isTrusted, isMoving: controller.isMoving, config: state.config,
            move: { source, destination in Task { await controller.move(from: source, to: destination) } },
            requestTrust: {
                // 一覧に Patan を載せてから、その画面を開く
                MenuBarReader.requestTrust()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            },
            setHotkey: { hotkey in changeConfig { $0.hotkey = hotkey?.text } },
            setGlass: { glass in changeConfig { $0.glass = glass } },
            suspendHotkey: suspendHotkey)
    }
}
