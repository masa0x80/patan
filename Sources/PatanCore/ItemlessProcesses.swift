import Foundation

/// 項目を持たないとわかったプロセス。毎回すべてに問い合わせると遅いので、しばらく読み飛ばす。
public struct ItemlessProcesses: Sendable {
    /// 起動してからこの時間は、項目を後から出すことがあるので覚えない
    static let launchGrace: TimeInterval = 30

    private var confirmed: Set<Int32> = []
    /// 表示を制限している間に読んだもの。隠れている項目は、持っていないように見えることがある
    private var uncertain: Set<Int32> = []

    public init() {}

    public func contains(_ pid: Int32) -> Bool { confirmed.contains(pid) || uncertain.contains(pid) }

    public mutating func insert(_ pid: Int32, launchedAt: Date?, isRestricted: Bool, now: Date = .now) {
        if let launchedAt, now.timeIntervalSince(launchedAt) < Self.launchGrace { return }
        if isRestricted { uncertain.insert(pid) } else { confirmed.insert(pid) }
    }

    /// 隠すものが変わったので、制限中に読んだものは確かめ直す。
    public mutating func restrictionChanged() { uncertain = [] }

    public mutating func removeAll() {
        confirmed = []
        uncertain = []
    }
}
