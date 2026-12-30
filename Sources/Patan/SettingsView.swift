import AppKit
import PatanCore
import SwiftUI

/// 並び順・ホットキー・ガラスの設定画面。
struct SettingsView: View {
    let items: [MenuBarItem]
    /// すべて表示しても入りきらない項目
    let overflowing: Set<String>
    let isTrusted: Bool
    let isMoving: Bool
    let config: Config
    var move: (_ source: Int, _ destination: Int) -> Void = { _, _ in }
    var requestTrust: () -> Void = {}
    var setHotkey: (Hotkey?) -> Void = { _ in }
    var setGlass: (Config.Glass) -> Void = { _ in }
    /// 記録中は、登録済みのホットキーが先に反応しないよう止める
    var suspendHotkey: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("並び順").font(.headline)
                Text("上がメニューバーの左、下が右です。ドラッグで並べ替えられます。Patan より上の項目が、たたむと隠れます。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            list
            Form {
                LabeledContent("開閉のホットキー") {
                    HotkeyField(text: config.hotkey, onChange: setHotkey, onRecording: suspendHotkey)
                }
                Picker("ガラス", selection: Binding(get: { config.glass }, set: { setGlass($0) })) {
                    Text("クリア").tag(Config.Glass.clear)
                    Text("標準").tag(Config.Glass.regular)
                    Text("なし").tag(Config.Glass.off)
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(20)
        .frame(width: 420, height: 560)
    }

    @ViewBuilder private var list: some View {
        if !isTrusted {
            ContentUnavailableView {
                Label("アクセシビリティの許可が必要です", systemImage: "lock")
            } description: {
                Text("メニューバーの項目の位置を読み、動かすために使います。")
            } actions: {
                Button("システム設定を開く", action: requestTrust)
            }
            .frame(maxHeight: .infinity)
        } else if let boundary = items.firstIndex(where: { $0.id == MenuBarController.boundaryID }) {
            List {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    ItemRow(item: item, isBoundary: index == boundary,
                            isHidden: index < boundary && !item.isPinned, isOverflowing: overflowing.contains(item.id))
                        .moveDisabled(item.isPinned || isMoving)
                }
                .onMove { source, destination in
                    if let source = source.first { move(source, destination) }
                }
            }
            .clipShape(.rect(cornerRadius: 10))
            .overlay { if isMoving { ProgressView().controlSize(.small) } }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ItemRow: View {
    let item: MenuBarItem
    let isBoundary: Bool
    let isHidden: Bool
    let isOverflowing: Bool

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 18, height: 18)
            Text(item.name).fontWeight(isBoundary ? .semibold : .regular)
            Spacer()
            if isBoundary {
                Text("↑ たたむと隠れる　↓ 常に表示").font(.caption)
            } else if isOverflowing {
                Text("入りきらない").font(.caption)
                    .help("すべて表示しても入りきりません。メニューバーをスクロールすると出てきます")
            } else if item.isPinned {
                Image(systemName: "lock.fill").font(.caption).help("macOS が固定している項目です")
            }
        }
        .foregroundStyle(isBoundary ? AnyShapeStyle(.tint) : isHidden ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        .padding(.vertical, 2)
    }

    @ViewBuilder private var icon: some View {
        if isBoundary {
            Image(systemName: "chevron.left")
        } else if let symbol {
            Image(systemName: symbol)
        } else if let id = item.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        } else {
            Image(systemName: "app.dashed")
        }
    }

    private var symbol: String? {
        switch item.system {
        case .battery: "battery.75percent"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .clock: "clock"
        case .display: "sun.max"
        case .keyboard: "keyboard"
        case .sound: "speaker.wave.2"
        case .wifi: "wifi"
        case .screenMirroring: "rectangle.on.rectangle"
        case .controlCenter: "switch.2"
        case nil: item.systemID == nil ? nil : "menubar.rectangle"
        }
    }
}

/// クリックしてからキーを押すと、ホットキーを記録する。Esc で取り消し、Delete で割り当てなし。
private struct HotkeyField: View {
    let text: String?
    let onChange: (Hotkey?) -> Void
    let onRecording: (Bool) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? text.flatMap(Hotkey.init)?.symbol ?? "なし" : "キーを押す…（⌫ で解除）") {
            if monitor == nil { start() } else { stop() }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        onRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 53: stop()
            case 51:
                stop()
                onChange(nil)
            default:
                let modifiers: [(NSEvent.ModifierFlags, UInt32)] = [
                    (.command, 0x0100), (.shift, 0x0200), (.option, 0x0800), (.control, 0x1000),
                ]
                let bits = modifiers.reduce(UInt32(0)) { event.modifierFlags.contains($1.0) ? $0 | $1.1 : $0 }
                // 修飾キーのない文字など、使えない組み合わせは受け付けず、記録を続ける
                guard let hotkey = Hotkey(keyCode: UInt32(event.keyCode), modifiers: bits) else {
                    NSSound.beep()
                    return nil
                }
                stop()
                onChange(hotkey)
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        onRecording(false)
    }
}
