import Foundation

/// 可以直接显示给用户的错误（与 C# CocException、Kotlin CocException 对应）。
public struct CocError: Error, LocalizedError, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
    public var description: String { message }
}

/// 空白字符集合（与 JVM/Android 的 WS 常量一致，含全角空格与 BOM）。
public enum CocChars {
    public static let wsClass = "\\s\\u00a0\\u3000\\ufeff"
    public static let wsSet: Set<Swift.Character> = {
        var set = Set<Swift.Character>()
        for scalar in [" ", "\t", "\n", "\r", "\u{000B}", "\u{000C}", "\u{00A0}", "\u{3000}", "\u{FEFF}"] {
            set.insert(Swift.Character(scalar))
        }
        return set
    }()

    public static func isWhitespace(_ ch: Swift.Character) -> Bool {
        ch.isWhitespace || wsSet.contains(ch)
    }

    public static func cut(_ s: String?, _ max: Int) -> String {
        guard let s else { return "" }
        return String(s.prefix(max))
    }

    public static func newId() -> String {
        UUID().uuidString.lowercased()
    }
}

/// 简单的正则辅助工具。
public enum Rx {
    private static let anchorLock = NSLock()
    private static var anchoredCache: [String: NSRegularExpression] = [:]

    private static func anchored(_ rx: NSRegularExpression) -> NSRegularExpression {
        let key = "\(rx.options.rawValue):\(rx.pattern)"
        return anchorLock.withLock {
            if let hit = anchoredCache[key] { return hit }
            let compiled = make("\\A(?:\(rx.pattern))\\z", options: rx.options)
            anchoredCache[key] = compiled
            return compiled
        }
    }

    public static func make(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            fatalError("正则编译失败: \(pattern) -> \(error)")
        }
    }

    public static func fullMatch(_ rx: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return anchored(rx).firstMatch(in: s, options: [], range: range)
    }

    public static func matches(_ rx: NSRegularExpression, _ s: String) -> Bool {
        fullMatch(rx, s) != nil
    }

    public static func contains(_ rx: NSRegularExpression, _ s: String) -> Bool {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return rx.firstMatch(in: s, options: [], range: range) != nil
    }

    public static func firstMatch(_ rx: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return rx.firstMatch(in: s, options: [], range: range)
    }

    public static func allMatches(_ rx: NSRegularExpression, _ s: String) -> [NSTextCheckingResult] {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return rx.matches(in: s, options: [], range: range)
    }

    public static func group(_ m: NSTextCheckingResult, _ index: Int, in s: String) -> String? {
        guard index < m.numberOfRanges else { return nil }
        let r = m.range(at: index)
        guard r.location != NSNotFound, let sr = Range(r, in: s) else { return nil }
        return String(s[sr])
    }

    public static func range(_ m: NSTextCheckingResult, in s: String) -> Range<String.Index>? {
        Range(m.range, in: s)
    }

    public static func replace(_ rx: NSRegularExpression, in s: String, with template: String) -> String {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return rx.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: template)
    }

    public static func replace(_ rx: NSRegularExpression, in s: String, transform: (NSTextCheckingResult, String) -> String) -> String {
        let matches = allMatches(rx, s)
        guard !matches.isEmpty else { return s }
        var out = ""
        var cursor = s.startIndex
        for m in matches {
            guard let r = Range(m.range, in: s) else { continue }
            out.append(contentsOf: s[cursor..<r.lowerBound])
            out.append(transform(m, s))
            cursor = r.upperBound
        }
        out.append(contentsOf: s[cursor..<s.endIndex])
        return out
    }
}
