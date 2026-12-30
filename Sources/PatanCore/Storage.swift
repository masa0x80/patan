import Foundation

public struct AppPaths: Sendable {
    /// config.toml。dotfiles で管理しやすい場所に置く。
    public let config: URL
    /// アプリごとの表示状態など、端末固有のデータ
    public let data: URL

    public init(config: URL, data: URL) {
        self.config = config
        self.data = data
    }

    /// 開発時は環境変数 PATAN_HOME で保存先を切り替えられる。
    public static var standard: AppPaths {
        if let root = ProcessInfo.processInfo.environment["PATAN_HOME"], !root.isEmpty {
            let url = URL(fileURLWithPath: root, isDirectory: true)
            return AppPaths(config: url.appendingPathComponent("config"), data: url.appendingPathComponent("data"))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return AppPaths(
            config: home.appendingPathComponent(".config/patan", isDirectory: true),
            data: home.appendingPathComponent("Library/Application Support/Patan", isDirectory: true))
    }

    public var configFile: URL { config.appendingPathComponent("config.toml") }
    public var rosterFile: URL { data.appendingPathComponent("items.json") }
}

public enum JSONFile {
    /// ファイルがなければ nil、壊れていれば例外を投げる。
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    public static func write(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).writeFollowingLink(to: url)
    }
}

extension Data {
    public func writeFollowingLink(to url: URL) throws {
        // シンボリックリンク（dotfiles）を実ファイルで置き換えないよう、リンク先に書く
        let target = url.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(to: target, options: .atomic)
    }
}

public struct Config: Equatable, Sendable {
    /// メニューバーの背面に敷くガラスの種類
    public enum Glass: String, Sendable, CaseIterable {
        case clear, regular, off
    }

    /// 開閉のホットキー。nil なら割り当てない
    public var hotkey: String? = "ctrl+option+b"
    public var glass = Glass.clear
    /// 開いたときに使う幅の上限（ポイント）。nil なら、ノッチの右側の幅に合わせる
    public var maxWidth: Double?
    /// 開いてから自動でたたむまでの秒数。nil なら、自動ではたたまない
    public var autoCollapseSeconds: Double?

    public init() {}
}

extension Config: Decodable {
    private enum CodingKeys: String, CodingKey { case hotkey, glass, maxWidth, autoCollapseSeconds }

    /// 省略したときは既定値、空文字列は「割り当てない」として区別する。
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.hotkey) {
            let string = try c.decode(String.self, forKey: .hotkey)
            hotkey = string.isEmpty ? nil : string
        }
        if let name = try c.decodeIfPresent(String.self, forKey: .glass) {
            guard let value = Glass(rawValue: name) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .glass, in: c, debugDescription: "clear・regular・off のどれかを指定してください")
            }
            glass = value
        }
        func number(_ key: CodingKeys) throws -> Double? {
            do {
                return try c.decodeIfPresent(Double.self, forKey: key)
            } catch {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "数値を指定してください")
            }
        }
        maxWidth = try number(.maxWidth)
        autoCollapseSeconds = try number(.autoCollapseSeconds)
    }
}

/// 使われないまま決まった時間が過ぎたかを数える。使っている間は進めず、終わってから数え直す。
public struct IdleCountdown: Sendable {
    private let limit: Duration
    private var start: ContinuousClock.Instant

    public init(limit: Duration, now: ContinuousClock.Instant) {
        self.limit = limit
        start = now
    }

    /// - Returns: 時間が過ぎたか
    public mutating func check(isInUse: Bool, now: ContinuousClock.Instant) -> Bool {
        if isInUse { start = now }
        return now - start >= limit
    }
}
