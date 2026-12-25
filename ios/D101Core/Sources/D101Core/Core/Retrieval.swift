import Foundation

public struct Chunk: Codable, Equatable, Sendable {
    public let id: Int
    public let heading: String
    public let text: String
    public init(id: Int, heading: String, text: String) {
        self.id = id
        self.heading = heading
        self.text = text
    }
}

public struct Hit: Equatable, Sendable {
    public let chunk: Chunk
    public let score: Double
    public init(chunk: Chunk, score: Double) {
        self.chunk = chunk
        self.score = score
    }
}

/// 长文切块与检索：中文二元分词 + BM25，全部在本地完成。
public enum Retrieval {
    private static let headingRx = Rx.make(
        "#{1,6}[\(CocChars.wsClass)]+.+|第[一二三四五六七八九十百0-9]+[章节幕部回].{0,30}|【[^】]{1,30}】|[一二三四五六七八九十]+、.{1,30}|[0-9]+(\\.[0-9]+)*[.、\(CocChars.wsClass)][\(CocChars.wsClass)]*[^\(CocChars.wsClass)。，]{1,25}"
    )
    private static let hashesRx = Rx.make("\\A#+[\(CocChars.wsClass)]*")
    private static let sentencesRx = Rx.make("[^。！？!?]+[。！？!?”」]*")
    private static let wordsRx = Rx.make("[a-z0-9]+|[\\u3400-\\u9fff]+")

    public static func splitChunks(_ text: String, size: Int = 700) -> [Chunk] {
        var out: [Chunk] = []
        var title = ""
        var buf = ""
        func flush() {
            let s = buf.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty {
                out.append(Chunk(id: out.count, heading: title, text: s))
            }
            buf.removeAll(keepingCapacity: true)
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && Rx.matches(headingRx, t) {
                flush()
                title = Rx.replace(hashesRx, in: t, with: "")
                continue
            }
            let pieces: [String]
            if t.count > size {
                let matched = Rx.allMatches(sentencesRx, t).compactMap { m in
                    Rx.range(m, in: t).map { String(t[$0]) }
                }
                pieces = matched.isEmpty ? [t] : matched
            } else {
                pieces = [t]
            }
            for piece in pieces {
                let chars = Array(piece)
                var i = 0
                repeat {
                    let end = min(chars.count, i + size)
                    let s = String(chars[i..<end])
                    if buf.count + s.count > size { flush() }
                    buf.append(s)
                    i += size
                } while i < chars.count
            }
            buf.append("\n")
        }
        flush()
        return out
    }

    public static func tokenize(_ s: String) -> [String] {
        let lower = s.lowercased()
        var tokens: [String] = []
        for m in Rx.allMatches(wordsRx, lower) {
            guard let r = Rx.range(m, in: lower) else { continue }
            let w = String(lower[r])
            guard let first = w.unicodeScalars.first else { continue }
            if first.value < 0x80 || w.count == 1 {
                tokens.append(w)
            } else {
                let chars = Array(w)
                for i in 0..<(chars.count - 1) {
                    tokens.append(String(chars[i...(i + 1)]))
                }
            }
        }
        return tokens
    }

    /// 粗略估算 token 数，宁多勿少。
    public static func estimateTokens(_ s: String) -> Int {
        var cjk = 0
        var utf16Len = 0
        for sc in s.unicodeScalars {
            if sc.value >= 0x2E80 { cjk += 1 }
            utf16Len += sc.utf16.count
        }
        return Int(ceil(Double(cjk) * 1.1 + Double(utf16Len - cjk) / 3.2))
    }
}

public final class Bm25 {
    private let chunks: [Chunk]
    private let tf: [[String: Int]]
    private let len: [Int]
    private var df: [String: Int] = [:]
    private let avg: Double

    public init(_ chunks: [Chunk]) {
        self.chunks = chunks
        var tfList: [[String: Int]] = []
        var lenList: [Int] = []
        tfList.reserveCapacity(chunks.count)
        lenList.reserveCapacity(chunks.count)
        for c in chunks {
            let toks = Retrieval.tokenize("\(c.heading) \(c.heading) \(c.text)")
            var counts: [String: Int] = [:]
            for t in toks { counts[t, default: 0] += 1 }
            tfList.append(counts)
            lenList.append(toks.count)
            for t in counts.keys { df[t, default: 0] += 1 }
        }
        self.tf = tfList
        self.len = lenList
        if lenList.isEmpty {
            self.avg = 1.0
        } else {
            let mean = Double(lenList.reduce(0, +)) / Double(lenList.count)
            self.avg = mean > 0 ? mean : 1.0
        }
    }

    public func search(_ query: String, limit: Int = 5) -> [Hit] {
        var seen = Set<String>()
        let terms = Retrieval.tokenize(query).filter { seen.insert($0).inserted }
        let n = Double(chunks.count)
        var hits: [Hit] = []
        for i in 0..<chunks.count {
            var score = 0.0
            let rowTf = tf[i]
            let docLen = Double(len[i])
            for t in terms {
                guard let f = rowTf[t] else { continue }
                let d = Double(df[t] ?? 0)
                let fd = Double(f)
                score += log(1.0 + (n - d + 0.5) / (d + 0.5)) * fd * 2.2 / (fd + 1.2 * (0.25 + 0.75 * docLen / avg))
            }
            if score > 0 {
                hits.append(Hit(chunk: chunks[i], score: score))
            }
        }
        hits.sort { $0.score > $1.score }
        if hits.count > limit { hits.removeLast(hits.count - limit) }
        return hits
    }
}
