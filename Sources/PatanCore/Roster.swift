import CoreGraphics

/// これまでに見た項目の名簿。入りきらない項目は macOS が位置を答えないので、見えたときに覚えておく。
public struct Roster: Equatable, Sendable, Codable {
    struct Entry: Equatable, Sendable, Codable {
        var id: String
        var bundleID: String
        var systemID: String?
        var name: String?
        /// 隣との隙間を含む幅
        var width: CGFloat
        /// Patan のアイコンより右（常に表示する側）にあるか
        var isRight: Bool

        var system: MenuBarItem.System? {
            MenuBarItem(id: id, bundleID: bundleID, systemID: systemID, name: "", frame: .zero).system
        }
    }

    /// 左から右の順
    var entries: [Entry] = []

    public init() {}

    /// 一緒に出たり隠れたりする単位。アプリは、アイコンがいくつあっても 1 つ。
    public struct Unit: Equatable, Sendable {
        public var bundleID: String?
        public var system: MenuBarItem.System?
        public var width: CGFloat

        /// 幅は変わることがあるので比べない
        public func isSame(as other: Unit) -> Bool { bundleID == other.bundleID && system == other.system }
    }

    public func contains(bundleID: String) -> Bool { entries.contains { $0.bundleID == bundleID } }

    /// 知っている項目のうち、最も広いものの幅
    public var widest: CGFloat { entries.map(\.width).max() ?? 0 }

    /// 読み取った並びを反映する。載っていない項目は、これまでの位置に残す。
    /// - Parameter isBeyondLeft: 知っている項目を隠して初めて見えたもの。入りきらない項目は左端から
    ///   順に消えるので、新しい項目は、知っているどれよりも左にある
    public mutating func merge(_ layout: MenuBarLayout, isBeyondLeft: Bool = false) {
        let boundary = layout.boundaryIndex
        let read: [Entry] = layout.items.enumerated().compactMap { index, item in
            guard item.id != layout.boundaryID, let bundleID = item.bundleID else { return nil }
            return Entry(id: item.id, bundleID: bundleID, systemID: item.systemID, name: item.name,
                         width: layout.pitch(at: index), isRight: index > boundary)
        }
        // 知っている項目は、その項目たちが占めていた場所に、読んだ順で入れ直す
        let known = Set(entries.map(\.id))
        var replacements = read.filter { known.contains($0.id) }.makeIterator()
        let readIDs = Set(read.map(\.id))
        for index in entries.indices where readIDs.contains(entries[index].id) {
            if let next = replacements.next() { entries[index] = next }
        }
        // 新しい項目は、すぐ右の項目の手前に入れる
        var nextID: String?
        for entry in read.reversed() {
            if !known.contains(entry.id) {
                let index = isBeyondLeft && !entry.isRight ? 0
                    : nextID.flatMap { id in entries.firstIndex { $0.id == id } }
                        ?? (entry.isRight ? entries.count : entries.firstIndex(where: \.isRight) ?? entries.count)
                entries.insert(entry, at: index)
            }
            nextID = entry.id
        }
    }

    /// 間の項目を隠したまま動かした結果を反映する。merge では、隠れていた項目との前後がわからない。
    public mutating func move(_ id: String, before nextID: String?, isRight: Bool) {
        guard let source = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries.remove(at: source)
        entry.isRight = isRight
        // 次が Patan のアイコンなら、左側の最後に入れる
        let index = nextID.flatMap { id in entries.firstIndex { $0.id == id } }
            ?? (isRight ? entries.count : entries.firstIndex(where: \.isRight) ?? entries.count)
        entries.insert(entry, at: index)
    }

    /// 設定画面に出す、動いているすべての項目。入りきらないものも含む。
    public func items(running: Set<String>, boundary: MenuBarItem) -> [MenuBarItem] {
        func list(isRight: Bool) -> [MenuBarItem] {
            entries.filter { $0.isRight == isRight && running.contains($0.bundleID) }.map {
                MenuBarItem(id: $0.id, bundleID: $0.bundleID, systemID: $0.systemID, name: $0.name ?? $0.bundleID,
                            frame: .zero)
            }
        }
        return list(isRight: false) + [boundary] + list(isRight: true)
    }

    /// 動かすときに出しておくもの。
    public func units(containing ids: Set<String>, running: Set<String>) -> [Unit] {
        let targets = entries.filter { ids.contains($0.id) }
        return hiddenUnits(running: running).filter { unit in
            targets.contains { $0.system != nil ? $0.system == unit.system : $0.bundleID == unit.bundleID }
        }
    }

    /// 表示されるはずなのに、読めなかった項目を除く。
    /// - Parameter limit: 使える幅。これを超えるものは、入りきらなかっただけなので残す
    public mutating func forgetMissing(
        from layout: MenuBarLayout, under plan: VisibilityPlan?, running: Set<String>, unreadable: Set<String>,
        limit: CGFloat
    ) {
        let read = Set(layout.items.map(\.id))
        entries.removeAll { entry in
            let item = MenuBarItem(
                id: entry.id, bundleID: entry.bundleID, systemID: entry.systemID, name: "", frame: .zero)
            return !read.contains(entry.id) && running.contains(entry.bundleID)
                && !unreadable.contains(entry.bundleID) && plan?.shows(item) != false
                && layout.width + entry.width <= limit
        }
    }

    // MARK: - 隠すものと出すもの

    /// 1 つでも右側にアイコンがあるアプリ
    private var rightApps: Set<String> { Set(entries.filter { $0.isRight && $0.system == nil }.map(\.bundleID)) }

    /// 左側にあって隠せるもの。左から右の順
    public func hiddenUnits(running: Set<String>) -> [Unit] {
        let right = rightApps
        var units: [Unit] = []
        for entry in entries where !entry.isRight && running.contains(entry.bundleID) {
            if let system = entry.system {
                guard system != .clock, system != .controlCenter else { continue }
                units.append(Unit(system: system, width: entry.width))
            } else if VisibilityPlan.systemOwners.contains(entry.bundleID) || right.contains(entry.bundleID) {
                continue
            } else if let index = units.firstIndex(where: { $0.bundleID == entry.bundleID }) {
                units[index].width += entry.width
            } else {
                units.append(Unit(bundleID: entry.bundleID, width: entry.width))
            }
        }
        return units
    }

    /// - Parameters:
    ///   - showing: 左側のうち、出しておくもの。空なら、すべてたたむ
    ///   - alwaysShown: Patan 自身と、位置を答えないアプリ
    public func plan(showing: [Unit] = [], alwaysShown: Set<String>) -> VisibilityPlan {
        let left = Set(entries.filter { !$0.isRight }.compactMap(\.system)).subtracting([.clock, .controlCenter])
        let systems = Set(MenuBarItem.System.allCases).subtracting(left).union(showing.compactMap(\.system))
        return VisibilityPlan(
            systems: systems, bundleIDs: rightApps.union(alwaysShown).union(showing.compactMap(\.bundleID)))
    }
}

/// 入りきらない項目のうち、一度に見せる範囲。
public struct Page: Equatable, Sendable {
    public let range: Range<Int>
    /// 右端から、いくつ左へ送ったか
    public let offset: Int
    public let total: Int

    /// - Parameters:
    ///   - widths: 左から右の順の幅
    ///   - capacity: 使える幅。1 つも入らなくても、1 つは出す
    ///   - offset: 右端からいくつ左へ送るか。行き過ぎていれば、左端が見える位置にとどめる
    public init(widths: [CGFloat], capacity: CGFloat, offset: Int) {
        total = widths.count
        func start(endingAt end: Int) -> Int {
            var start = end, used: CGFloat = 0
            while start > 0, start == end || used + widths[start - 1] <= capacity {
                start -= 1
                used += widths[start]
            }
            return start
        }
        var offset = max(0, min(offset, max(0, widths.count - 1)))
        // 左端がすでに見えているなら、右へ詰めて空きを作らない
        while offset > 0, start(endingAt: widths.count - offset + 1) == 0 { offset -= 1 }
        self.offset = offset
        let end = widths.count - offset
        range = start(endingAt: end)..<end
    }

    public var hasMoreOnLeft: Bool { range.lowerBound > 0 }
    public var isComplete: Bool { range.count == total }
}
