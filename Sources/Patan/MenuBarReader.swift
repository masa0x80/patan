import AppKit
import ApplicationServices
import PatanCore

/// 他のアプリのメニューバー項目を Accessibility で読み取る。
nonisolated enum MenuBarReader {
    struct App: Sendable {
        let pid: pid_t
        let bundleID: String?
        let name: String
        let launchDate: Date?
    }

    struct Snapshot: Sendable {
        var items: [MenuBarItem] = []
        /// 応答しない、または位置を答えないアプリ
        var unreadable: Set<String> = []
        /// 項目を 1 つも持たないプロセス
        var withoutItems: Set<pid_t> = []
    }

    private enum Reading {
        case items([MenuBarItem])
        case unreadable
        case timedOut
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        // kAXTrustedCheckOptionPrompt は Swift 6 の並行性検査を通らないので、値を直接書く
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// 項目を持ちうるアプリ。XPC サービスや拡張機能は数が多く、項目を持たないので除く。
    @MainActor static func candidates() -> [App] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.processIdentifier != getpid(),
                  !["xpc", "appex"].contains(app.bundleURL?.pathExtension ?? "") else { return nil }
            return App(
                pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                name: app.localizedName ?? app.bundleIdentifier ?? "?", launchDate: app.launchDate)
        }
    }

    /// アプリごとにプロセス間通信が要るので、メインスレッドの外で同時に読む。
    @concurrent static func read(_ apps: [App]) async -> Snapshot {
        var readings = readAll(apps, timeout: 0.1)
        // 忙しいだけのアプリを取りこぼさないよう、時間切れのものは長めに待って読み直す
        let late = readings.indices.filter { if case .timedOut = readings[$0] { true } else { false } }
        for (index, reading) in zip(late, readAll(late.map { apps[$0] }, timeout: 0.5)) { readings[index] = reading }

        var snapshot = Snapshot()
        for (app, reading) in zip(apps, readings) {
            switch reading {
            case .items(let items):
                snapshot.items += items
                if items.isEmpty { snapshot.withoutItems.insert(app.pid) }
            case .unreadable, .timedOut: if let id = app.bundleID { snapshot.unreadable.insert(id) }
            }
        }
        return snapshot
    }

    private static func readAll(_ apps: [App], timeout: Float) -> [Reading] {
        var readings = [Reading](repeating: .timedOut, count: apps.count)
        readings.withUnsafeMutableBufferPointer { buffer in
            // 要素ごとに別の場所へ書くので競合しない
            nonisolated(unsafe) let buffer = buffer
            DispatchQueue.concurrentPerform(iterations: apps.count) { buffer[$0] = read(apps[$0], timeout: timeout) }
        }
        return readings
    }

    private static func read(_ app: App, timeout: Float) -> Reading {
        let element = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, "AXExtrasMenuBar" as CFString, &value) {
        case .success: break
        case .cannotComplete: return .timedOut
        default:
            // 役割さえ答えないのは、Accessibility を閉じているアプリ
            var names: CFArray?
            guard AXUIElementCopyAttributeNames(element, &names) == .success,
                  let names = names as? [String] else { return .items([]) }
            return names.contains(kAXRoleAttribute) ? .items([]) : .unreadable
        }
        guard let bar = value, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return .items([]) }
        guard let children = attribute(kAXChildrenAttribute, of: bar as! AXUIElement) as? [AXUIElement] else {
            return .items([])
        }

        var items: [MenuBarItem] = []
        for (index, child) in children.enumerated() {
            guard let frame = frame(of: child) else { return .unreadable }
            // macOS の項目は、識別子が 1 つ内側の要素に付いていることがある
            let inner = (attribute(kAXChildrenAttribute, of: child) as? [AXUIElement])?.first
            func text(_ name: String) -> String? {
                [child, inner].lazy.compactMap { $0.flatMap { attribute(name, of: $0) as? String } }
                    .first { !$0.isEmpty }
            }
            let identifier = text(kAXIdentifierAttribute)
            let isSystem = identifier?.hasPrefix(MenuBarItem.systemPrefix) == true
            var item = MenuBarItem(
                id: "\(app.bundleID ?? String(app.pid))/\(identifier ?? String(index))",
                bundleID: app.bundleID, systemID: isSystem ? identifier : nil, name: app.name, frame: frame)
            if let name = item.system.map(name(of:)) ?? (isSystem ? text(kAXDescriptionAttribute) : nil) {
                item = MenuBarItem(
                    id: item.id, bundleID: item.bundleID, systemID: item.systemID, name: name, frame: frame)
            }
            items.append(item)
        }
        return .items(items)
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(kAXPositionAttribute, of: element), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(kAXSizeAttribute, of: element), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }

    private static func name(of system: MenuBarItem.System) -> String {
        switch system {
        case .battery: "バッテリー"
        case .bluetooth: "Bluetooth"
        case .clock: "時計"
        case .display: "ディスプレイ"
        case .keyboard: "入力ソース"
        case .sound: "サウンド"
        case .wifi: "Wi-Fi"
        case .screenMirroring: "画面ミラーリング"
        case .controlCenter: "コントロールセンター"
        }
    }
}
