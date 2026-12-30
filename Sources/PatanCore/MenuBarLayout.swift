import CoreGraphics

/// メニューバーの右側に並ぶ項目。座標は画面の左上が原点（Accessibility と CGEvent の座標系）。
public struct MenuBarItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let bundleID: String?
    /// macOS 自身の項目の識別子（例: com.apple.menuextra.wifi）
    public let systemID: String?
    public let name: String
    public let frame: CGRect

    public init(id: String, bundleID: String?, systemID: String? = nil, name: String, frame: CGRect) {
        self.id = id
        self.bundleID = bundleID
        self.systemID = systemID
        self.name = name
        self.frame = frame
    }

    /// 時計とコントロールセンターは macOS が右端に固定していて、動かせない。
    public var isPinned: Bool { system == .clock || system == .controlCenter }

    /// macOS が個別に隠せる項目。値は表示制限の API に渡す番号
    public enum System: Int, CaseIterable, Sendable {
        case battery, bluetooth, clock, display, keyboard, sound, wifi, screenMirroring, controlCenter
    }

    public var system: System? {
        if bundleID == Self.inputMenuOwner { return .keyboard }
        guard let systemID, systemID.hasPrefix(Self.systemPrefix) else { return nil }
        return switch systemID.dropFirst(Self.systemPrefix.count) {
        case "battery": .battery
        case "bluetooth": .bluetooth
        case "clock": .clock
        case "display", "displays": .display
        case "textinput", "keyboard": .keyboard
        case "sound": .sound
        case "wifi": .wifi
        case "screenmirroring", "screen-mirroring": .screenMirroring
        case "controlcenter": .controlCenter
        default: nil
        }
    }

    public static let systemPrefix = "com.apple.menuextra."
    /// 入力ソースのメニューだけを表示するプロセス
    static let inputMenuOwner = "com.apple.TextInputMenuAgent"
}

/// 表示制限をかけるときに残すもの。
public struct VisibilityPlan: Equatable, Sendable {
    public var systemItems: Set<Int>
    public var bundleIDs: Set<String>

    /// macOS 自身の項目を表示しているプロセス。項目単位で隠すので、アプリとしては許可する
    static let systemOwners: Set<String> = [
        "com.apple.MenuBarAgent", "com.apple.controlcenter", MenuBarItem.inputMenuOwner,
    ]

    public init(systems: Set<MenuBarItem.System>, bundleIDs: Set<String>) {
        systemItems = Set(systems.map(\.rawValue))
        self.bundleIDs = bundleIDs.union(Self.systemOwners)
        // 入力ソースは、項目として外しても、アプリとして許可していると残る
        if !systems.contains(.keyboard) { self.bundleIDs.remove(MenuBarItem.inputMenuOwner) }
    }

    public func shows(_ item: MenuBarItem) -> Bool {
        if let system = item.system { return systemItems.contains(system.rawValue) }
        return item.bundleID.map(bundleIDs.contains) ?? false
    }
}

/// ある時点の並び。Patan のアイコン（境目）より左がたたむと隠れ、右が残る。
public struct MenuBarLayout: Equatable, Sendable {
    /// 左から右の順
    public let items: [MenuBarItem]
    public let boundaryID: String
    /// 項目を読み取った画面
    public let display: CGRect

    /// 画面が複数あると項目も画面ごとに報告されることがあるので、最も多く載っている画面だけを使う。
    /// 境目の画面が違うときは、右端からの距離が同じ位置に置き直す。
    public init?(items: [MenuBarItem], boundary: MenuBarItem, displays: [CGRect]) {
        func display(of item: MenuBarItem) -> CGRect? {
            displays.first { $0.contains(CGPoint(x: item.frame.midX, y: item.frame.midY)) }
        }
        guard let home = display(of: boundary) else { return nil }
        let visible = items.filter { $0.frame.width > 0 }
        let counts = displays.map { screen in (screen, visible.count { display(of: $0) == screen }) }
        // 同数なら、ずれの心配がない境目の画面を優先する
        let best = counts.max { ($0.1, $0.0 == home ? 1 : 0) < ($1.1, $1.0 == home ? 1 : 0) }
        let target = best.map { $0.1 > 0 ? $0.0 : home } ?? home

        let moved = MenuBarItem(
            id: boundary.id, bundleID: boundary.bundleID, name: boundary.name,
            frame: boundary.frame.offsetBy(dx: target.maxX - home.maxX, dy: target.minY - home.minY))
        self.items = (visible.filter { display(of: $0) == target && $0.id != boundary.id } + [moved])
            .sorted { $0.frame.midX < $1.frame.midX }
        boundaryID = boundary.id
        self.display = target
    }

    public var boundaryIndex: Int { items.firstIndex { $0.id == boundaryID } ?? 0 }

    /// 制限をかけている間に読んだ並びから、隠れているものを除く。隠れた項目は古い位置を答えることがある。
    public func visible(under plan: VisibilityPlan) -> MenuBarLayout {
        MenuBarLayout(items: items.filter { $0.id == boundaryID || plan.shows($0) }, boundaryID: boundaryID, display: display)
    }

    private init(items: [MenuBarItem], boundaryID: String, display: CGRect) {
        self.items = items
        self.boundaryID = boundaryID
        self.display = display
    }

    /// 隣の項目との隙間も含めた、1 つ分の幅
    func pitch(at index: Int) -> CGFloat {
        let next = index + 1 < items.count ? items[index + 1].frame.minX : items[index].frame.maxX
        return next - items[index].frame.minX
    }

    /// 並んでいる項目の左端から、画面の右端までの幅。
    public var width: CGFloat { display.maxX - (items.map(\.frame.minX).min() ?? display.maxX) }

    /// 制限をかけ、隠した項目の分だけ詰まった後の幅。
    public func width(under plan: VisibilityPlan) -> CGFloat {
        items.indices.reduce(0) { total, index in
            items[index].id == boundaryID || plan.shows(items[index]) ? total + pitch(at: index) : total
        } + display.maxX - (items.last?.frame.maxX ?? display.maxX)
    }
}

/// 並べ替え 1 回分のドラッグ。
public struct ItemMove: Equatable, Sendable {
    public let itemID: String
    /// 動かした後の並び
    public let order: [String]
    public let from: CGPoint
    public let to: CGPoint

    /// - Parameters:
    ///   - source: 動かす項目の位置
    ///   - destination: 入れる位置。動かす前の並びで「この項目の手前」を指す（SwiftUI の onMove と同じ）
    public init?(in layout: MenuBarLayout, from source: Int, to destination: Int) {
        let items = layout.items
        guard items.indices.contains(source), !items[source].isPinned else { return nil }
        // 右端に固定された項目より右には置けない
        let limit = items.firstIndex(where: \.isPinned) ?? items.count
        let destination = min(max(0, destination), limit)
        guard destination != source, destination != source + 1 else { return nil }

        var order = items.map(\.id)
        let id = order.remove(at: source)
        order.insert(id, at: destination > source ? destination - 1 : destination)

        // 隣の項目の中央を越えたところで入れ替わるので、その項目の向こう側の端で離す
        let inset: CGFloat = 2
        let y = items[source].frame.midY
        let x = destination > source ? items[destination - 1].frame.maxX - inset : items[destination].frame.minX + inset
        itemID = id
        self.order = order
        from = CGPoint(x: items[source].frame.midX, y: y)
        to = CGPoint(x: x, y: y)
    }

    /// 動かした後に読んだ並びが、意図どおりか。途中で増減した項目は無視する。
    public func isSatisfied(by layout: MenuBarLayout) -> Bool {
        let actual = layout.items.map(\.id)
        guard actual.contains(itemID) else { return false }
        return actual.filter(order.contains) == order.filter(actual.contains)
    }
}
