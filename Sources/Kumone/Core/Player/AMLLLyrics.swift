import Foundation

/// AMLL TTML 人工逐字歌词源（0.5.25，独立实现）。
/// 数据来自 amll-dev/amll-ttml-db（CC0-1.0），运行时按网易云 id /
/// QQ mid 直取文件，不打包任何歌词；jsDelivr 优先、raw 兜底。
/// 解析 TTML 的行/逐字时间、翻译行与和声行（x-bg）。
enum AMLLLyrics {
    private static let bases = [
        "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/",
        "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/",
    ]

    /// 按平台 id 直取；取不到返回 nil 交回既有歌词链路。
    static func fetch(neteaseID: Int?, qqID: String?) async -> ParsedLyrics? {
        var paths: [String] = []
        if let neteaseID, neteaseID > 0 {
            paths.append("ncm-lyrics/\(neteaseID).ttml")
        }
        if let qqID, !qqID.isEmpty {
            paths.append("qq-lyrics/\(qqID).ttml")
        }
        for path in paths {
            for base in bases {
                guard let url = URL(string: base + path) else { continue }
                var request = URLRequest(url: url, timeoutInterval: 10)
                request.cachePolicy = .returnCacheDataElseLoad
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let text = String(data: data, encoding: .utf8),
                      let parsed = parseTTML(text), parsed.hasUsableLyrics
                else { continue }
                return parsed
            }
        }
        return nil
    }

    static func parseTTML(_ text: String) -> ParsedLyrics? {
        let delegate = TTMLDelegate()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = delegate
        guard parser.parse(), !delegate.lines.isEmpty else { return nil }
        var out = ParsedLyrics()
        out.lines = delegate.lines.sorted { $0.time < $1.time }
            .enumerated().map { index, line in
                var line = line
                line = LyricLine(id: index, time: line.time, end: line.end,
                                 text: line.text, translation: line.translation,
                                 romaji: line.romaji, words: line.words)
                return line
            }
        out.contributor = delegate.contributor
        return out
    }

    /// TTML 时间：`mm:ss.mmm`、`hh:mm:ss.mmm` 或纯秒数。
    static func parseTime(_ raw: String?) -> TimeInterval? {
        guard let raw, !raw.isEmpty else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix("s"), let value = Double(trimmed.dropLast()) {
            return value
        }
        let parts = trimmed.split(separator: ":").map(String.init)
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var total: TimeInterval = 0
        for part in parts {
            guard let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return total
    }
}

private final class TTMLDelegate: NSObject, XMLParserDelegate {
    var lines: [LyricLine] = []
    var contributor: String?

    private var inParagraph = false
    private var lineBegin: TimeInterval = 0
    private var lineEnd: TimeInterval = 0
    private var words: [LyricWord] = []
    private var plainText = ""
    private var translation: String?
    private var background: String?
    /// 当前 span 角色：nil 主唱、x-translation 翻译、x-bg 和声。
    private var spanRoles: [String?] = []
    private var spanBegin: [TimeInterval?] = []
    private var spanEnd: [TimeInterval?] = []
    private var capturingMeta = false
    private var metaText = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch name {
        case "p":
            inParagraph = true
            lineBegin = AMLLLyrics.parseTime(attributeDict["begin"]) ?? 0
            lineEnd = AMLLLyrics.parseTime(attributeDict["end"]) ?? lineBegin
            words = []
            plainText = ""
            translation = nil
            background = nil
            spanRoles = []
            spanBegin = []
            spanEnd = []
        case "span" where inParagraph:
            let role = attributeDict["ttm:role"] ?? attributeDict["role"]
            spanRoles.append(role)
            spanBegin.append(AMLLLyrics.parseTime(attributeDict["begin"]))
            spanEnd.append(AMLLLyrics.parseTime(attributeDict["end"]))
        case "meta":
            capturingMeta = attributeDict.values.contains {
                $0.lowercased().contains("author") || $0.lowercased().contains("ttml")
            }
            metaText = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturingMeta { metaText += string }
        guard inParagraph else { return }
        let role = spanRoles.last ?? nil
        switch role {
        case "x-translation":
            translation = (translation ?? "") + string
        case "x-bg":
            background = (background ?? "") + string
        default:
            plainText += string
            if let begin = spanBegin.last ?? nil {
                let end = (spanEnd.last ?? nil) ?? begin
                if !string.isEmpty {
                    words.append(LyricWord(
                        text: string, start: begin,
                        duration: max(0, end - begin)))
                }
            }
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.split(separator: ":").last.map(String.init) ?? elementName
        switch name {
        case "span" where inParagraph:
            if !spanRoles.isEmpty { spanRoles.removeLast() }
            if !spanBegin.isEmpty { spanBegin.removeLast() }
            if !spanEnd.isEmpty { spanEnd.removeLast() }
        case "p" where inParagraph:
            inParagraph = false
            let text = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            var lineTranslation = translation?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let background = background?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !background.isEmpty {
                // 和声行小字显示在主歌词下方：并入翻译槽位并标注，
                // 无翻译时直接占该槽位（渲染层已是小字弱化样式）。
                let bgLine = "（\(background)）"
                lineTranslation = lineTranslation.map { "\($0)\n\(bgLine)" } ?? bgLine
            }
            let end = lineEnd > lineBegin ? lineEnd
                : (words.last?.end ?? lineBegin + 5)
            lines.append(LyricLine(
                id: lines.count, time: lineBegin, end: end, text: text,
                translation: lineTranslation,
                words: words.isEmpty ? nil : words))
        case "meta":
            if capturingMeta, contributor == nil {
                let value = metaText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { contributor = value }
            }
            capturingMeta = false
        default:
            break
        }
    }
}
