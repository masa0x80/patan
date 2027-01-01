/// 並びを読み直す間隔。見た目に影響しない間は、減らすか止める。
public struct RefreshPacing: Equatable, Sendable {
    public enum PauseReason: Hashable, Sendable { case screenAsleep, screenLocked, sessionInactive }

    public var isCollapsed = false
    private var reasons: Set<PauseReason> = []

    public init() {}

    public var isPaused: Bool { !reasons.isEmpty }

    /// 次に読み直すまでの秒数。止めている間は nil
    public var interval: Double? {
        // 起動と終了は通知で受け取るので、たたんでいる間に追うのは、残した項目の幅の変化だけでよい
        isPaused ? nil : isCollapsed ? 30 : 5
    }

    public mutating func pause(_ reason: PauseReason) { reasons.insert(reason) }
    public mutating func resume(_ reason: PauseReason) { reasons.remove(reason) }
    /// 利用者が操作したなら、画面は見えている。復帰の通知を取りこぼしても止まったままにしない
    public mutating func resumeAll() { reasons = [] }
}
