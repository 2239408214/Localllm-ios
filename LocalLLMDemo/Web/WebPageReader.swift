import Foundation

struct WebPage: Equatable {
    var url: String
    var title: String
    var text: String
}

/// 把网页 HTML 变成可入库的纯文本。只做「够用」的抽取，不追求 Readability 那种精度。
struct WebPageReader {
    private let maxBytes = 600_000
    private let timeout: TimeInterval = 12

    func read(_ urlString: String) async -> WebPage? {
        guard let url = URL(string: urlString),
              url.scheme == "https" || url.scheme == "http"
        else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode)
        else { return nil }

        let html = Self.decode(data, response: http) ?? String(decoding: data.prefix(maxBytes), as: UTF8.self)
        let text = Self.plainText(from: html)
        guard text.count >= 150 else { return nil }

        return WebPage(
            url: urlString,
            title: Self.extractTitle(from: html) ?? url.host ?? urlString,
            text: String(text.prefix(40_000))
        )
    }

    // MARK: HTML → 文本

    static func plainText(from html: String) -> String {
        var text = html

        text = text.replacingOccurrences(
            of: "(?is)<script[^>]*>.*?</script>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(
            of: "(?is)<style[^>]*>.*?</style>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(
            of: "(?is)<noscript[^>]*>.*?</noscript>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(
            of: "(?s)<!--.*?-->", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(
            of: "(?is)<(br|/p|/div|/li|/tr|/h[1-6])[^>]*>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(
            of: "(?s)<[^>]+>", with: " ", options: .regularExpression)

        text = decodeEntities(text)
        text = text.replacingOccurrences(of: "[\\t\\u{00A0}\\u{3000}]+", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeEntities(_ text: String) -> String {
        var result = text
        let named: [String: String] = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">",
            "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&mdash;": "—",
            "&ndash;": "–", "&hellip;": "…", "&middot;": "·", "&rsquo;": "’"
        ]
        for (entity, value) in named {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        // 数字实体 &#123; / &#x1F600;
        if let regex = try? NSRegularExpression(pattern: "&#(x?[0-9A-Fa-f]+);") {
            let ns = result as NSString
            var offset = 0
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            for match in matches {
                guard match.numberOfRanges == 2 else { continue }
                let raw = ns.substring(with: match.range(at: 1))
                let value = raw.hasPrefix("x")
                    ? UInt32(raw.dropFirst(), radix: 16)
                    : UInt32(raw)
                guard let scalarValue = value, let scalar = Unicode.Scalar(scalarValue) else { continue }
                let range = NSRange(location: match.range.location + offset, length: match.range.length)
                result = (result as NSString).replacingCharacters(in: range, with: String(Character(scalar)))
                offset += String(Character(scalar)).count - match.range.length
            }
        }
        return result
    }

    static func extractTitle(from html: String) -> String? {
        guard let match = html.range(of: "(?is)<title[^>]*>(.*?)</title>", options: .regularExpression) else {
            return nil
        }
        var title = String(html[match])
        title = title.replacingOccurrences(of: "(?is)</?title[^>]*>", with: "", options: .regularExpression)
        title = decodeEntities(title).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : String(title.prefix(80))
    }

    private static func decode(_ data: Data, response: HTTPURLResponse) -> String? {
        let charset = (response.textEncodingName ?? "").lowercased()
        if charset.contains("gb") {
            let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            if let text = String(data: data, encoding: gb) { return text }
        }
        return String(data: data, encoding: .utf8)
    }
}
