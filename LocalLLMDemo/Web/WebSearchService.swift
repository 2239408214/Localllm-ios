import Foundation

// MARK: - 结果与来源

struct WebSearchResult: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let snippet: String
    let url: String
}

enum SearchProvider: String, CaseIterable, Identifiable {
    case bingRSS
    case serper

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bingRSS: return "Bing（免 Key）"
        case .serper: return "Serper / Google（需 Key）"
        }
    }
}

enum WebSearchError: LocalizedError {
    case badQuery
    case httpStatus(Int)
    case emptyResults
    case missingKey
    case parseFailed

    var errorDescription: String? {
        switch self {
        case .badQuery: return "搜索词无法编码"
        case .httpStatus(let code): return "搜索请求失败（HTTP \(code)）"
        case .emptyResults: return "没有搜到结果"
        case .missingKey: return "还没有填 Serper API Key"
        case .parseFailed: return "搜索结果解析失败"
        }
    }
}

// MARK: - 服务

/// 只做两件事：把问题变成查询词、把结果变成能塞进 prompt 的短文本。
struct WebSearchService {
    func search(_ query: String, provider: SearchProvider, serperKey: String) async throws -> [WebSearchResult] {
        switch provider {
        case .bingRSS:
            return try await searchBingRSS(query)
        case .serper:
            let key = serperKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { throw WebSearchError.missingKey }
            return try await searchSerper(query, key: key)
        }
    }

    // MARK: Bing RSS（免 Key）

    private func searchBingRSS(_ query: String) async throws -> [WebSearchResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://cn.bing.com/search?q=\(encoded)&format=rss&count=8")
        else { throw WebSearchError.badQuery }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw WebSearchError.httpStatus(http.statusCode)
        }

        let parser = RSSFeedParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else { throw WebSearchError.parseFailed }
        let results = parser.items.prefix(8).map { item in
            WebSearchResult(
                title: Self.clean(item.title),
                snippet: Self.clean(item.description),
                url: item.link
            )
        }
        guard !results.isEmpty else { throw WebSearchError.emptyResults }
        return Array(results)
    }

    // MARK: Serper（需 Key）

    private func searchSerper(_ query: String, key: String) async throws -> [WebSearchResult] {
        guard let url = URL(string: "https://google.serper.dev/search") else { throw WebSearchError.badQuery }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue(key, forHTTPHeaderField: "X-API-KEY")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["q": query, "num": 6])

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw WebSearchError.httpStatus(http.statusCode)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let organic = root["organic"] as? [[String: Any]]
        else { throw WebSearchError.parseFailed }

        let results: [WebSearchResult] = organic.prefix(6).map { entry in
            WebSearchResult(
                title: Self.clean(entry["title"] as? String ?? ""),
                snippet: Self.clean(entry["snippet"] as? String ?? ""),
                url: entry["link"] as? String ?? ""
            )
        }
        guard !results.isEmpty else { throw WebSearchError.emptyResults }
        return results
    }

    // MARK: 文本整理

    /// 去掉 RSS 里夹带的 HTML 标签与多余空白
    static func clean(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "&nbsp;", with: " ")
        result = result.replacingOccurrences(of: "&amp;", with: "&")
        result = result.replacingOccurrences(of: "&quot;", with: "\"")
        result = result.replacingOccurrences(of: "&#39;", with: "'")
        result = result.replacingOccurrences(of: "&lt;", with: "<")
        result = result.replacingOccurrences(of: "&gt;", with: ">")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 检索结果 → prompt 片段。只喂标题 + 两三句摘要，0.5B 吃不下太多。
    static func contextBlock(from results: [WebSearchResult]) -> String {
        guard !results.isEmpty else { return "" }
        var lines: [String] = []
        lines.append("【联网检索结果】以下内容来自网络，可能与问题无关，请自行取舍，不要原样复述：")
        for (index, result) in results.prefix(5).enumerated() {
            let snippet = result.snippet.count > 120 ? String(result.snippet.prefix(120)) : result.snippet
            lines.append("\(index + 1). \(result.title)：\(snippet)")
        }
        lines.append("请优先依据以上资料回答；资料不足以回答时，直接说不知道，不要编造。")
        return lines.joined(separator: "\n")
    }
}

// MARK: - RSS 解析

private final class RSSFeedParser: NSObject, XMLParserDelegate {
    struct Item {
        var title = ""
        var link = ""
        var description = ""
    }

    private(set) var items: [Item] = []
    private var current = Item()
    private var buffer = ""
    private var inItem = false

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        buffer = ""
        if elementName == "item" {
            inItem = true
            current = Item()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName: String?) {
        let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard inItem else { return }
        switch elementName {
        case "title": current.title = value
        case "link": current.link = value
        case "description": current.description = value
        case "item":
            inItem = false
            if !current.link.isEmpty { items.append(current) }
        default: break
        }
        buffer = ""
    }
}
