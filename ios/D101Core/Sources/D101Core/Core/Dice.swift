import Foundation
import Security

/// 返回 1...sides 的整数。测试时可注入固定序列。
public typealias Rng = (Int) -> Int

public struct DiceGroup: Codable, Equatable, Sendable {
    public let count: Int
    public let sides: Int
    public let rolls: [Int]
    public init(count: Int, sides: Int, rolls: [Int]) {
        self.count = count
        self.sides = sides
        self.rolls = rolls
    }
}

public struct DiceResult: Codable, Equatable, Sendable {
    public let expr: String
    public let total: Int
    public let groups: [DiceGroup]
    public init(expr: String, total: Int, groups: [DiceGroup]) {
        self.expr = expr
        self.total = total
        self.groups = groups
    }
}

public struct DiceRange: Codable, Equatable, Sendable {
    public let min: Int
    public let max: Int
    public init(min: Int, max: Int) {
        self.min = min
        self.max = max
    }
}

public struct PercentileRoll: Codable, Equatable, Sendable {
    public let value: Int
    public let units: Int
    public let tens: [Int]
    public let bonus: Int
    public init(value: Int, units: Int, tens: [Int], bonus: Int) {
        self.value = value
        self.units = units
        self.tens = tens
        self.bonus = bonus
    }
}

public enum Dice {
    private static let maxDice = 100
    private static let maxSides = 1000

    /// 基于系统密码学随机数的掷骰源。
    public static let crypto: Rng = { sides in
        precondition(sides >= 1)
        let bound = UInt32(sides)
        let limit = UInt32.max - (UInt32.max % bound)
        var v: UInt32 = 0
        repeat {
            let status = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &v)
            if status != errSecSuccess {
                v = UInt32.random(in: 0...UInt32.max)
                break
            }
        } while v >= limit
        return Int(v % bound) + 1
    }

    private indirect enum Node {
        case num(Int)
        case thr(Int, Int)
        case neg(Node)
        case bin(Swift.Character, Node, Node)
    }

    private static let timesRx = Rx.make("[×xX]")
    private static let minusRx = Rx.make("[－—–−]")
    private static let spacesRx = Rx.make("[\(CocChars.wsClass)]+")

    /// 全角符号转半角。
    public static func halfWidth(_ s: String) -> String {
        var out = String()
        out.reserveCapacity(s.count)
        for sc in s.unicodeScalars {
            if sc.value >= 0xFF01 && sc.value <= 0xFF5E, let hw = UnicodeScalar(sc.value - 0xFEE0) {
                out.unicodeScalars.append(hw)
            } else {
                out.unicodeScalars.append(sc)
            }
        }
        return out
    }

    /// 中文键盘输入网址时，冒号、斜杠和点常是全角或句号。
    public static func address(_ s: String) -> String {
        halfWidth(s).replacingOccurrences(of: "。", with: ".").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalize(_ expr: String) -> String {
        var s = halfWidth(expr)
        s = Rx.replace(timesRx, in: s, with: "*")
        s = Rx.replace(minusRx, in: s, with: "-")
        s = Rx.replace(spacesRx, in: s, with: "")
        return s.uppercased()
    }

    private static func bad(_ expr: String) -> CocError {
        CocError("无法识别的骰子表达式：\(expr)")
    }

    private final class Parser {
        let source: String
        let chars: [Swift.Character]
        var i = 0
        var dice = 0

        init(_ source: String) {
            self.source = source
            self.chars = Array(Dice.normalize(source))
        }

        var cur: Swift.Character { i < chars.count ? chars[i] : "\0" }

        func parse() throws -> Node {
            if chars.isEmpty || chars.count > 100 { throw Dice.bad(source) }
            let root = try sum()
            if i == chars.count { return root }
            throw Dice.bad(source)
        }

        func readInt() -> Int? {
            let start = i
            while i - start < 6 && cur >= "0" && cur <= "9" { i += 1 }
            if i == start { return nil }
            return Int(String(chars[start..<i]))
        }

        func factor() throws -> Node {
            switch cur {
            case "-":
                i += 1
                return .neg(try factor())
            case "+":
                i += 1
                return try factor()
            case "(":
                i += 1
                let inner = try sum()
                guard cur == ")" else { throw Dice.bad(source) }
                i += 1
                return inner
            default:
                break
            }
            let n = readInt()
            if cur != "D" {
                guard let v = n else { throw Dice.bad(source) }
                return .num(v)
            }
            i += 1
            let count = n ?? 1
            let sides = readInt() ?? 100
            dice += count
            if count < 1 || sides < 1 || sides > Dice.maxSides || dice > Dice.maxDice {
                throw Dice.bad(source)
            }
            return .thr(count, sides)
        }

        func product() throws -> Node {
            var a = try factor()
            while cur == "*" {
                i += 1
                a = .bin("*", a, try factor())
            }
            return a
        }

        func sum() throws -> Node {
            var a = try product()
            while cur == "+" || cur == "-" {
                let op = chars[i]
                i += 1
                a = .bin(op, a, try product())
            }
            return a
        }
    }

    private static func checkedApply(_ op: Swift.Character, _ a: Int, _ b: Int, expr: String) throws -> Int {
        // 对齐 JVM 32 位 Int 溢出判定
        let a32 = Int32(truncatingIfNeeded: a)
        let b32 = Int32(truncatingIfNeeded: b)
        let (val, overflow): (Int32, Bool)
        switch op {
        case "+": (val, overflow) = a32.addingReportingOverflow(b32)
        case "-": (val, overflow) = a32.subtractingReportingOverflow(b32)
        default: (val, overflow) = a32.multipliedReportingOverflow(by: b32)
        }
        if overflow { throw bad(expr) }
        return Int(val)
    }

    private static func checkedNeg(_ a: Int, expr: String) throws -> Int {
        if a == Int(Int32.min) { return a }
        return -a
    }

    public static func roll(_ expr: String, rng: Rng = crypto) throws -> DiceResult {
        var groups: [DiceGroup] = []
        func eval(_ n: Node) throws -> Int {
            switch n {
            case .num(let v): return v
            case .neg(let a): return try checkedNeg(eval(a), expr: expr)
            case .bin(let op, let a, let b):
                let av = try eval(a)
                let bv = try eval(b)
                return try checkedApply(op, av, bv, expr: expr)
            case .thr(let count, let sides):
                let rolls = (0..<count).map { _ in rng(sides) }
                groups.append(DiceGroup(count: count, sides: sides, rolls: rolls))
                return rolls.reduce(0, +)
            }
        }
        let root = try Parser(expr).parse()
        return DiceResult(expr: normalize(expr), total: try eval(root), groups: groups)
    }

    public static func range(_ expr: String) throws -> DiceRange {
        func eval(_ n: Node) throws -> DiceRange {
            switch n {
            case .num(let v): return DiceRange(min: v, max: v)
            case .thr(let count, let sides): return DiceRange(min: count, max: count * sides)
            case .neg(let a):
                let r = try eval(a)
                return DiceRange(min: -r.max, max: -r.min)
            case .bin(let op, let a, let b):
                let ra = try eval(a)
                let rb = try eval(b)
                switch op {
                case "+":
                    return DiceRange(
                        min: try checkedApply("+", ra.min, rb.min, expr: expr),
                        max: try checkedApply("+", ra.max, rb.max, expr: expr)
                    )
                case "-":
                    return DiceRange(
                        min: try checkedApply("-", ra.min, rb.max, expr: expr),
                        max: try checkedApply("-", ra.max, rb.min, expr: expr)
                    )
                default:
                    let products = [
                        try checkedApply("*", ra.min, rb.min, expr: expr),
                        try checkedApply("*", ra.min, rb.max, expr: expr),
                        try checkedApply("*", ra.max, rb.min, expr: expr),
                        try checkedApply("*", ra.max, rb.max, expr: expr),
                    ]
                    return DiceRange(min: products.min()!, max: products.max()!)
                }
            }
        }
        let root = try Parser(expr).parse()
        return try eval(root)
    }

    /// 百分骰。奖励骰取最低结果，惩罚骰取最高结果；00 与 0 组合为 100。
    public static func percentile(bonus: Int = 0, rng: Rng = crypto) -> PercentileRoll {
        let n = Swift.max(-3, Swift.min(3, bonus))
        let units = rng(10) % 10
        let tens = (0..<(1 + abs(n))).map { _ in rng(10) % 10 }
        let values = tens.map { t -> Int in
            let v = t * 10 + units
            return v == 0 ? 100 : v
        }
        let picked = n > 0 ? values.min()! : values.max()!
        return PercentileRoll(value: picked, units: units, tens: tens, bonus: n)
    }
}
