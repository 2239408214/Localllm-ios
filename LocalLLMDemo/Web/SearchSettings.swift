import Combine
import Foundation

// MARK: - 搜索设置

@MainActor
final class SearchSettings: ObservableObject {
    @Published var autoSearchEnabled: Bool {
        didSet { defaults.set(autoSearchEnabled, forKey: Keys.auto) }
    }
    @Published var provider: SearchProvider {
        didSet { defaults.set(provider.rawValue, forKey: Keys.provider) }
    }
    @Published var serperKey: String {
        didSet { defaults.set(serperKey, forKey: Keys.serperKey) }
    }

    private enum Keys {
        static let auto = "webSearchAuto"
        static let provider = "webSearchProvider"
        static let serperKey = "webSearchSerperKey"
    }

    private let defaults = UserDefaults.standard

    init() {
        autoSearchEnabled = defaults.bool(forKey: Keys.auto)
        let raw = defaults.string(forKey: Keys.provider) ?? SearchProvider.bingRSS.rawValue
        provider = SearchProvider(rawValue: raw) ?? .bingRSS
        serperKey = defaults.string(forKey: Keys.serperKey) ?? ""
    }
}

// MARK: - 判断规则

/// 让 0.5B 自己判断「这题要不要联网」不靠谱，用规则兜住两头：
/// 提问前看关键词，回答后看它是不是在说「我不知道」。
enum SearchHeuristics {
    private static let realtimeKeywords: [String] = [
        "今天", "现在", "目前", "最新", "最近", "新闻", "天气", "气温",
        "股价", "汇率", "比分", "赛程", "票房", "销量", "价格", "多少钱",
        "发布", "上线", "更新", "版本", "政策", "法规", "选举", "当选",
        "谁是", "谁是", "什么时候", "哪一年", "多少度", "实时", "今年", "明年"
    ]

    static func looksRealTime(_ text: String) -> Bool {
        guard text.count >= 3 else { return false }
        return realtimeKeywords.contains { text.contains($0) }
    }

    private static let refusalKeywords: [String] = [
        "我无法", "无法获取", "无法回答", "无法确定", "不能获取", "没有联网",
        "未联网", "截止到", "截至", "资料不足", "不清楚", "我不知道", "抱歉，我",
        "作为一个", "语言模型"
    ]

    static func looksLikeRefusal(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return refusalKeywords.contains { text.contains($0) }
    }
}
