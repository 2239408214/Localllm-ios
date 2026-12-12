import Foundation

/// 一次完整的「联网 → 读正文 → 入库 → 检索」流程。
/// 任何一步失败都退回上一步的产物：读不到正文就用搜索摘要，检索不到就用全部来源。
@MainActor
struct WebResearchPipeline {
    let search: WebSearchService
    let reader: WebPageReader
    let knowledgeBase: KnowledgeBase

    struct Outcome {
        var context: String = ""
        var sources: [WebSearchResult] = []
        var pagesRead: Int = 0
        var chunksStored: Int = 0
        var chunksUsed: Int = 0
        var didSearch: Bool = false
    }

    func run(
        query: String,
        provider: SearchProvider,
        serperKey: String,
        maxPages: Int = 3,
        progress: (String) -> Void
    ) async -> Outcome {
        var outcome = Outcome()

        // ① 搜索
        progress("① 搜索中…")
        let results: [WebSearchResult]
        do {
            results = try await search.search(query, provider: provider, serperKey: serperKey)
        } catch {
            progress("搜索失败：\(error.localizedDescription)")
            return outcome
        }
        guard !results.isEmpty else {
            progress("没搜到结果")
            return outcome
        }
        outcome.didSearch = true
        outcome.sources = Array(results.prefix(5))

        // ② 读取网页正文
        var pages: [WebPage] = []
        let targets = results.prefix(maxPages)
        for (index, result) in targets.enumerated() {
            progress("② 读取网页 \(index + 1)/\(targets.count)…")
            if let page = await reader.read(result.url) {
                pages.append(page)
            }
        }
        outcome.pagesRead = pages.count

        guard !pages.isEmpty else {
            // 正文读不到（很多站防抓）→ 退回搜索摘要，至少能答
            outcome.context = WebSearchService.contextBlock(from: outcome.sources)
            progress("正文读取失败，改用搜索摘要")
            return outcome
        }

        // ③ 切块入库
        progress("③ 存入知识库…")
        for page in pages {
            outcome.chunksStored += knowledgeBase.addPage(page)
        }

        // ④ 检索
        progress("④ 检索相关片段…")
        let hits = knowledgeBase.search(query, limit: 3)
        outcome.chunksUsed = hits.count
        outcome.context = KnowledgeBase.contextBlock(from: hits)

        // ⑤ 兜底：知识库里检索不到，就用搜索摘要
        if outcome.context.isEmpty {
            outcome.context = WebSearchService.contextBlock(from: outcome.sources)
            progress("没检索到片段，改用搜索摘要")
        } else {
            progress("⑤ 资料就绪（\(outcome.chunksUsed) 段）")
        }
        return outcome
    }
}
