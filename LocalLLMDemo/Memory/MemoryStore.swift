import Combine
import Foundation

// MARK: - 记忆条目

struct MemoryItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var createdAt = Date()
    var enabled = true
}

// MARK: - 记忆库

/// 长期记忆的本地存储：每条是一句「关于用户的事实」，
/// 生成前按顺序拼进 system prompt。不做训练，不改模型权重。
@MainActor
final class MemoryStore: ObservableObject {
    @Published private(set) var items: [MemoryItem] = []

    /// 拼进 prompt 的最大条数与总字数，避免把 2048 的上下文挤爆。
    private static let maxInjectedItems = 8
    private static let maxInjectedCharacters = 600
    private static let maxItems = 60
    private static let maxCharactersPerItem = 160

    private let fileURL: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        fileURL = documents.appendingPathComponent("memories.json")
        load()
    }

    var enabledCount: Int { items.filter { $0.enabled }.count }

    /// 注入 system prompt 的片段；没有启用项时返回空串。
    var promptFragment: String {
        var lines: [String] = []
        var total = 0
        for item in items where item.enabled {
            guard lines.count < Self.maxInjectedItems else { break }
            guard total + item.text.count <= Self.maxInjectedCharacters else { break }
            total += item.text.count
            lines.append("- \(item.text)")
        }
        guard !lines.isEmpty else { return "" }
        return "\n\n以下是关于用户的已知信息，回答时自然利用，不要逐条复述：\n" + lines.joined(separator: "\n")
    }

    // MARK: 增删改

    @discardableResult
    func add(_ raw: String) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if text.count > Self.maxCharactersPerItem {
            text = String(text.prefix(Self.maxCharactersPerItem))
        }
        guard !items.contains(where: { $0.text == text }) else { return false }

        items.insert(MemoryItem(text: text), at: 0)
        if items.count > Self.maxItems {
            items.removeLast(items.count - Self.maxItems)
        }
        save()
        return true
    }

    func remove(_ item: MemoryItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func setEnabled(_ item: MemoryItem, _ enabled: Bool) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].enabled = enabled
        save()
    }

    func removeAll() {
        items.removeAll()
        save()
    }

    // MARK: 落盘

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([MemoryItem].self, from: data) else { return }
        items = decoded
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
