import Foundation
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Office XML 解析基类：禁止 DTD 与外部实体。
final class XmlStreamParser: NSObject, XMLParserDelegate {
    var text = ""
    private let onStart: (String, [String: String]) -> Void
    private let onEnd: (String, String) -> Void

    init(onStart: @escaping (String, [String: String]) -> Void, onEnd: @escaping (String, String) -> Void) {
        self.onStart = onStart
        self.onEnd = onEnd
    }

    static func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...])
        }
        return elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = Self.localName(elementName)
        onStart(name, attributeDict)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text.append(string)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = Self.localName(elementName)
        onEnd(name, text)
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        Data()
    }

    static func parse(_ xml: Data, onStart: @escaping (String, [String: String]) -> Void, onEnd: @escaping (String, String) -> Void) throws {
        let prefix = String(data: xml.prefix(2048), encoding: .utf8) ?? ""
        if prefix.range(of: "<!DOCTYPE", options: .caseInsensitive) != nil {
            throw CocError("不允许 DTD")
        }
        let parser = XMLParser(data: xml)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        let delegate = XmlStreamParser(onStart: onStart, onEnd: onEnd)
        parser.delegate = delegate
        if !parser.parse() {
            throw CocError("XML 解析失败：\(parser.parserError?.localizedDescription ?? "未知错误")")
        }
    }
}

public enum Documents {
    /// 解码文本文件：BOM → UTF-8 → GB18030。
    public static func decode(_ b: Data) -> String {
        let bytes = [UInt8](b)
        func at(_ i: Int) -> UInt8 { i < bytes.count ? bytes[i] : 0 }
        if bytes.count >= 2 && at(0) == 0xFF && at(1) == 0xFE {
            return String(data: b.subdata(in: 2..<b.count), encoding: .utf16LittleEndian) ?? ""
        }
        if bytes.count >= 2 && at(0) == 0xFE && at(1) == 0xFF {
            return String(data: b.subdata(in: 2..<b.count), encoding: .utf16BigEndian) ?? ""
        }
        let skip = (bytes.count >= 3 && at(0) == 0xEF && at(1) == 0xBB && at(2) == 0xBF) ? 3 : 0
        let slice = skip == 0 ? b : b.subdata(in: skip..<b.count)
        if let utf8 = String(data: slice, encoding: .utf8) {
            return utf8
        }
        #if canImport(CoreFoundation)
        let cfEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let gb = String(data: b, encoding: String.Encoding(rawValue: cfEnc)) {
            return gb
        }
        #endif
        return String(decoding: slice, as: UTF8.self)
    }

    public static func readDocx(_ data: Data) throws -> String {
        do {
            let files = try ZipUtil.unzip(data) { $0 == "word/document.xml" }
            guard let xml = files["word/document.xml"] else {
                throw CocError("缺少正文")
            }
            let skip: Set<String> = ["Fallback", "del", "pPr", "rPr"]
            var skipping = 0
            var out = ""
            var curText = ""
            try XmlStreamParser.parse(xml, onStart: { name, _ in
                if skip.contains(name) { skipping += 1 }
                if skipping > 0 { return }
                switch name {
                case "t": curText = ""
                case "tab": out.append("\t")
                case "br", "cr": out.append("\n")
                default: break
                }
            }, onEnd: { name, _ in
                // 在下方使用独立缓冲，此处不用
                if skip.contains(name) { skipping -= 1 }
                if skipping > 0 { return }
                if name == "p" { out.append("\n\n") }
                _ = curText
            })
            // 精确收集 w:t 内容
            out = ""
            skipping = 0
            let delegate = DocxHandler()
            let parser = XMLParser(data: xml)
            parser.shouldResolveExternalEntities = false
            parser.shouldProcessNamespaces = false
            parser.delegate = delegate
            guard parser.parse() else { throw CocError("Word XML 解析失败") }
            return tidy(delegate.out)
        } catch {
            throw CocError("无法读取这个 Word 文件。请确认它是 .docx；旧版 .doc 请先另存为 .docx")
        }
    }

    private final class DocxHandler: NSObject, XMLParserDelegate {
        let skip: Set<String> = ["Fallback", "del", "pPr", "rPr"]
        var skipping = 0
        var out = ""
        var curText = ""
        var inText = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = XmlStreamParser.localName(elementName)
            if skip.contains(name) { skipping += 1 }
            if skipping > 0 { return }
            switch name {
            case "t":
                curText = ""
                inText = true
            case "tab": out.append("\t")
            case "br", "cr": out.append("\n")
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if skipping == 0 && inText { curText.append(string) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = XmlStreamParser.localName(elementName)
            if skip.contains(name) { skipping -= 1; return }
            if skipping > 0 { return }
            switch name {
            case "t":
                out.append(curText)
                inText = false
            case "p":
                out.append("\n\n")
            default: break
            }
        }

        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { Data() }
    }

    private static let controlRx = Rx.make("[\\x00-\\x08\\x0b\\x0c\\x0e-\\x1f]")
    private static let lineTailRx = Rx.make("[ \\t]+\\n")
    private static let manyLinesRx = Rx.make("\\n{3,}")

    public static func tidy(_ s: String) -> String {
        var x = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        x = Rx.replace(controlRx, in: x, with: "")
        x = Rx.replace(lineTailRx, in: x, with: "\n")
        x = Rx.replace(manyLinesRx, in: x, with: "\n\n")
        return x.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let endedRx = Rx.make("[。！？；：…”」』）.!?:]\\z")
    private static let newBlockRx = Rx.make("\\A[\(CocChars.wsClass)第【#●·\\-0-9]")
    private static let englishEndRx = Rx.make("[A-Za-z,]\\z")
    private static let englishStartRx = Rx.make("\\A[A-Za-z]")

    /// PDF 按版面断行，把句中的硬换行接回去，保留段落和标题。
    public static func joinPdfLines(_ s: String) -> String {
        let lines = tidy(s).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let widths = lines.map(\.count).filter { $0 > 8 }.sorted()
        let full = widths.isEmpty ? 0.0 : Double(widths[Int(Double(widths.count) * 0.7)]) * 0.8
        var out = ""
        for (i, l) in lines.enumerated() {
            out.append(l)
            guard i + 1 < lines.count else { break }
            let next = lines[i + 1]
            let wrapped = l.count > 8 && Double(l.count) >= full && !next.isEmpty
                && !Rx.contains(endedRx, l) && !Rx.contains(newBlockRx, next)
            if !wrapped {
                out.append("\n")
            } else if Rx.contains(englishEndRx, l) && Rx.contains(englishStartRx, next) {
                out.append(" ")
            }
        }
        return out
    }

    /// 使用系统 PDFKit 逐页提取文字。
    public static func readPdfPages(_ data: Data, onProgress: (Int, Int) -> Void = { _, _ in }) throws -> [String] {
        #if canImport(PDFKit)
        guard let doc = PDFDocument(data: data) else {
            throw CocError("无法打开这个 PDF 文件，请确认文件没有损坏")
        }
        if doc.isLocked {
            throw CocError("这个 PDF 有密码保护，请先解除密码后再导入")
        }
        let total = doc.pageCount
        var pages: [String] = []
        pages.reserveCapacity(total)
        for i in 0..<total {
            onProgress(i + 1, total)
            pages.append(doc.page(at: i)?.string ?? "")
        }
        return pages
        #else
        throw CocError("当前平台不支持 PDF 提取")
        #endif
    }
}
