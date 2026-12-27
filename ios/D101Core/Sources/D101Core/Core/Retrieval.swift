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
        var tokens: [String] = []
        let scalars = Array(s.unicodeScalars)
        var i = 0
        let n = scalars.count
        while i < n {
            let v = scalars[i].value
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x41 && v <= 0x5A) || (v >= 0x30 && v <= 0x39) {
                let start = i
                var word: [UInt8] = []
                while i < n {
                    let c = scalars[i].value
                    if (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) {
                        word.append(UInt8(c))
                    } else if c >= 0x41 && c <= 0x5A {
                        word.append(UInt8(c + 32))
                    } else {
                        break
                    }
                    i += 1
                }
                if i > start { tokens.append(String(decoding: word, as: UTF8.self)) }
            } else if v >= 0x3400 && v <= 0x9FFF {
                let start = i
                i += 1
                while i < n && scalars[i].value >= 0x3400 && scalars[i].value <= 0x9FFF { i += 1 }
                if i - start == 1 {
                    tokens.append(String(scalars[start]))
                } else {
                    for k in start..<(i - 1) {
                        var str = String()
                        str.unicodeScalars.append(scalars[k])
                        str.unicodeScalars.append(scalars[k + 1])
                        tokens.append(str)
                    }
                }
            } else {
                i += 1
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
    private var index: [String: (idf: Double, postings: [(doc: Int, tf: Int)])] = [:]
    private let docNorm: [Double]

    public init(_ chunks: [Chunk]) {
        self.chunks = chunks
        let n = chunks.count
        var docLen: [Int] = []
        docLen.reserveCapacity(n)
        var totalLen = 0
        var counts: [String: Int] = [:]
        var postings: [String: [(doc: Int, tf: Int)]] = [:]
        for (i, c) in chunks.enumerated() {
            counts.removeAll(keepingCapacity: true)
            let hToks = Retrieval.tokenize(c.heading)
            for t in hToks { counts[t, default: 0] += 2 }
            let bToks = Retrieval.tokenize(c.text)
            for t in bToks { counts[t, default: 0] += 1 }
            let len = hToks.count * 2 + bToks.count
            docLen.append(len)
            totalLen += len
            for (t, tf) in counts {
                postings[t, default: []].append((i, tf))
            }
        }
        let avg = n > 0 && totalLen > 0 ? Double(totalLen) / Double(n) : 1.0
        self.docNorm = docLen.map { 1.2 * (0.25 + 0.75 * Double($0) / avg) }
        let nd = Double(n)
        for (term, list) in postings {
            let df = Double(list.count)
            let idf = log(1.0 + (nd - df + 0.5) / (df + 0.5))
            index[term] = (idf, list)
        }
    }

    public func search(_ query: String, limit: Int = 5) -> [Hit] {
        let n = chunks.count
        guard n > 0, limit > 0, !query.isEmpty else { return [] }
        let rawTerms = Retrieval.tokenize(query)
        guard !rawTerms.isEmpty else { return [] }
        var seen = Set<String>()
        var scores = [Double](repeating: 0.0, count: n)
        var touched: [Int] = []
        for t in rawTerms where seen.insert(t).inserted {
            guard let entry = index[t] else { continue }
            for (doc, tf) in entry.postings {
                if scores[doc] == 0.0 { touched.append(doc) }
                let fd = Double(tf)
                scores[doc] += entry.idf * fd * 2.2 / (fd + docNorm[doc])
            }
        }
        guard !touched.isEmpty else { return [] }
        touched.sort { a, b in scores[a] != scores[b] ? scores[a] > scores[b] : a < b }
        let take = min(limit, touched.count)
        var hits: [Hit] = []
        hits.reserveCapacity(take)
        for i in 0..<take {
            let doc = touched[i]
            hits.append(Hit(chunk: chunks[doc], score: scores[doc]))
        }
        return hits
    }
}
