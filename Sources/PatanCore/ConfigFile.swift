import Foundation
import TOMLDecoder

/// config.toml の読み書き。
public enum ConfigFile {
    public struct Failure: LocalizedError {
        public let errorDescription: String?
    }

    /// 初めて作るときの内容。省略できる設定も、書き方がわかるように載せる
    static let template = """
        # Patan の設定。直接編集したときは、Patan を起動し直してください

        # 開閉のホットキー。"" にすると割り当てなし
        hotkey = "ctrl+option+b"

        # 項目の背面のガラス: "clear"（クリア） "regular"（標準） "off"（なし）
        glass = "clear"

        # 開いてから自動でたたむまでの秒数。省略すると、自動ではたたまない
        # autoCollapseSeconds = 5

        # 開いたときに使う幅の上限（ポイント）。省略すると、ノッチの右側の幅に合わせる
        # maxWidth = 620

        """

    public static func parse(_ text: String) throws -> Config {
        do {
            // 5 のように小数点のない値も、秒数や幅として受け付ける
            return try TOMLDecoder(isLenient: true).decode(Config.self, from: text)
        } catch let error as TOMLError {
            throw Failure(errorDescription: error.description)
        } catch let DecodingError.dataCorrupted(context), let DecodingError.typeMismatch(_, context),
                let DecodingError.valueNotFound(_, context), let DecodingError.keyNotFound(_, context) {
            // 文法の誤りの行番号は、内側のエラーにだけ入っている
            if let error = context.underlyingError as? TOMLError { throw Failure(errorDescription: error.description) }
            let key = context.codingPath.last.map { "\($0.stringValue): " } ?? ""
            throw Failure(errorDescription: key + context.debugDescription)
        }
    }

    /// 設定画面で変えられるホットキーとガラスのうち、変わった値だけを書き換える。コメントや並び、知らない設定はそのまま残す。
    /// TOML を書き出すライブラリーはコメントを残さないため、文字列として置き換え、結果を読み直して確かめる。
    /// - Parameter text: いまの内容。ファイルがなければ nil
    public static func updating(_ text: String?, with config: Config) throws -> String {
        var text = text ?? template
        let current = try parse(text)
        if current.hotkey != config.hotkey { set("hotkey", to: quoted(config.hotkey ?? ""), in: &text) }
        if current.glass != config.glass { set("glass", to: quoted(config.glass.rawValue), in: &text) }
        guard try parse(text) == config else {
            throw Failure(errorDescription: "設定ファイルを書き換えられません。直接編集してください")
        }
        return text
    }

    private static func quoted(_ string: String) -> String {
        "\"" + string.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func set(_ key: String, to value: String, in text: inout String) {
        // [表] より後は、その表の設定になる
        let end = text.range(of: #"(?m)^[ \t]*\["#, options: .regularExpression)?.lowerBound ?? text.endIndex
        let name = #"(?m)^[ \t]*"# + key + #"[ \t]*=[ \t]*"#
        if let head = text.range(of: name, options: .regularExpression, range: text.startIndex..<end),
           let old = text.range(
               of: #"^("(\\.|[^"\\])*"|'[^']*'|[^\s#]+)"#, options: .regularExpression, range: head.upperBound..<end) {
            text.replaceSubrange(old, with: value)
        } else {
            var before = text[..<end]
            while before.last?.isWhitespace == true { before.removeLast() }
            let gap = text[before.endIndex...]
            text = before + (before.isEmpty ? "" : "\n") + "\(key) = \(value)" + (gap.isEmpty ? "\n" : gap)
        }
    }
}
