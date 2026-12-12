import Combine
import Foundation
import SwiftUI

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    var id = UUID()
    let role: Role
    var content: String
}

@MainActor
final class ChatDemoViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var inputText: String = ""
    @Published var isGenerating: Bool = false
    @Published var isLoadingModel: Bool = false
    @Published var isModelLoaded: Bool = false
    @Published var statusText: String = "尚未加载 .gguf 模型"
    /// Documents 里发现的 .gguf（按体积从大到小）
    @Published var localModels: [URL] = []
    /// 正在联网检索
    @Published var isSearching: Bool = false
    /// 下一条消息强制联网（输入框旁边的小地球）
    @Published var forceSearchNext: Bool = false
    /// 每条回复引用的网页
    @Published var sourcesByMessage: [UUID: [WebSearchResult]] = [:]

    /// 上下文长度。1.5B q4 在 4GB 运存机型上 2048 比较稳。
    var contextSize: Int32 = 2048
    var systemPrompt: String = "你是一个运行在 iPhone 本地的小助手，回答简洁、准确，用中文。"

    /// 长期记忆（事实库），与模型权重无关，只影响 prompt。
    let memoryStore = MemoryStore()
    /// 联网搜索开关与密钥
    let searchSettings = SearchSettings()
    /// 网页正文知识库（抓过的页面切块存这里，后续问题也能检索到）
    let knowledgeBase = KnowledgeBase()
    private let webSearch = WebSearchService()
    private let pageReader = WebPageReader()

    private let engine = LlamaEngine()
    private lazy var memoryExtractor = MemoryExtractor(engine: engine)
    private let downloader: HFModelDownloadManager
    private let conversationURL: URL
    private var generationTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private static let lastModelPathKey = "lastModelPath"
    private var lastLoadedModelURL: URL?
    private var loadedModelName: String?
    private var generationStartDate: Date?
    private var generatedCharacterCount = 0

    init(downloader: HFModelDownloadManager) {
        self.downloader = downloader
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.conversationURL = documents.appendingPathComponent("conversation.json")
        bindDownloader()
        loadConversation()
    }

    // MARK: 模型

    var defaultModelURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return documents.appendingPathComponent("model.gguf")
    }

    var modelDetailText: String {
        guard isModelLoaded else { return "未加载" }
        let name = loadedModelName ?? "model.gguf"
        return "\(name) · \(engine.contextSize) ctx"
    }

    private func bindDownloader() {
        downloader.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                guard case .completed(let url) = state else { return }
                if self.isModelLoaded,
                   self.lastLoadedModelURL?.standardizedFileURL == url.standardizedFileURL {
                    return
                }
                self.statusText = "下载完成，正在加载 \(url.lastPathComponent)…"
                self.loadModelAsync(from: url)
            }
            .store(in: &cancellables)
    }

    /// 启动时依次尝试：上次用过的模型 → model.gguf → Documents 里体积最大的 .gguf。
    func loadDefaultModelIfExists() {
        guard !isModelLoaded, !isLoadingModel else { return }

        refreshLocalModels()

        if let path = UserDefaults.standard.string(forKey: Self.lastModelPathKey),
           FileManager.default.fileExists(atPath: path) {
            loadModelAsync(from: URL(fileURLWithPath: path))
            return
        }
        if FileManager.default.fileExists(atPath: defaultModelURL.path) {
            loadModelAsync(from: defaultModelURL)
            return
        }
        // 装过 / 下过的模型文件名不一定是 model.gguf，直接扫目录
        if let largest = localModels.first {
            loadModelAsync(from: largest)
        }
    }

    /// 扫描 Documents 下的所有 .gguf，按体积降序。
    func refreshLocalModels() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: documents,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        localModels = contents
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .sorted { fileSize($0) > fileSize($1) }
    }

    func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    func importAndLoadModel(from pickedURL: URL) {
        let didAccess = pickedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { pickedURL.stopAccessingSecurityScopedResource() }
        }

        do {
            let destination = defaultModelURL
            let parent = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: pickedURL, to: destination)
            loadModelAsync(from: destination)
        } catch {
            statusText = "复制模型失败：\(error.localizedDescription)"
        }
    }

    func loadModelAsync(from url: URL) {
        guard !isLoadingModel else { return }
        stopGenerating()
        isLoadingModel = true
        isModelLoaded = false
        statusText = "正在加载模型：\(url.lastPathComponent)…"

        let engine = self.engine
        let contextSize = self.contextSize
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try engine.loadModel(at: url, contextSize: contextSize)
                }.value

                guard let self else { return }
                self.lastLoadedModelURL = url
                self.loadedModelName = "\(url.lastPathComponent) · \(engine.modelDescription)"
                self.isLoadingModel = false
                self.isModelLoaded = true
                self.statusText = "已加载：\(url.lastPathComponent)"
                UserDefaults.standard.set(url.path, forKey: Self.lastModelPathKey)
            } catch {
                guard let self else { return }
                self.lastLoadedModelURL = nil
                self.loadedModelName = nil
                self.isLoadingModel = false
                self.isModelLoaded = false
                self.statusText = error.localizedDescription
            }
        }
    }

    func unloadModel() {
        stopGenerating()
        engine.unloadModel()
        isModelLoaded = false
        lastLoadedModelURL = nil
        loadedModelName = nil
        statusText = "已卸载模型"
    }

    // MARK: 对话

    var canSend: Bool {
        isModelLoaded && !isLoadingModel && !isGenerating
            && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func sendMessage() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isModelLoaded, !isLoadingModel, !isGenerating else { return }

        inputText = ""
        messages.append(ChatMessage(role: .user, content: trimmed))

        let assistantIndex = messages.count
        messages.append(ChatMessage(role: .assistant, content: ""))
        isGenerating = true
        generationStartDate = Date()
        generatedCharacterCount = 0

        let wantsSearch = forceSearchNext
            || (searchSettings.autoSearchEnabled && SearchHeuristics.looksRealTime(trimmed))
        forceSearchNext = false
        beginReply(at: assistantIndex, query: trimmed, searchFirst: wantsSearch, allowFallback: true)
    }

    /// 一条回复的完整流程：可选的联网检索 → 生成 → 结束处理（含「答不上来就重搜」）
    private func beginReply(at assistantIndex: Int, query: String, searchFirst: Bool, allowFallback: Bool) {
        isGenerating = true
        let engine = self.engine

        generationTask = Task { [weak self] in
            guard let self else { return }

            var webContext = ""
            var usedSearch = false

            if searchFirst {
                self.isSearching = true
                let outcome = await self.performResearch(query)
                self.isSearching = false
                usedSearch = outcome.didSearch
                webContext = outcome.context
                if !outcome.sources.isEmpty, assistantIndex < self.messages.count {
                    self.sourcesByMessage[self.messages[assistantIndex].id] = outcome.sources
                }
                if outcome.didSearch {
                    self.statusText = "已读取 \(outcome.pagesRead) 页 · 入库 \(outcome.chunksStored) 段 · 采用 \(outcome.chunksUsed) 段"
                } else {
                    self.statusText = "没搜到结果，直接作答"
                }
            }

            let turns = self.buildTurns(excludingLast: true, webContext: webContext)
            do {
                for try await piece in engine.streamChat(messages: turns, maxTokens: 512) {
                    if Task.isCancelled { break }
                    guard assistantIndex < self.messages.count else { break }
                    self.messages[assistantIndex].content += piece
                    self.generatedCharacterCount += piece.count
                }
            } catch is CancellationError {
                // 用户点了停止
            } catch {
                if assistantIndex < self.messages.count {
                    self.messages[assistantIndex].content += "\n[推理出错：\(error.localizedDescription)]"
                }
            }
            self.finishGeneration(at: assistantIndex, query: query, usedSearch: usedSearch, allowFallback: allowFallback)
        }
    }

    /// 搜索 → 读正文 → 入库 → 检索，返回可以拼进 prompt 的上下文
    private func performResearch(_ query: String) async -> WebResearchPipeline.Outcome {
        let pipeline = WebResearchPipeline(search: webSearch, reader: pageReader, knowledgeBase: knowledgeBase)
        return await pipeline.run(
            query: query,
            provider: searchSettings.provider,
            serperKey: searchSettings.serperKey
        ) { [weak self] message in
            self?.statusText = message
        }
    }

    func stopGenerating() {
        generationTask?.cancel()
        generationTask = nil
        guard isGenerating else { return }
        isGenerating = false
        if let last = messages.last, last.role == .assistant, last.content.isEmpty {
            messages[messages.count - 1].content = "（已停止生成）"
            saveConversation()
        }
    }

    func clearConversation() {
        stopGenerating()
        messages.removeAll()
        generationStartDate = nil
        generatedCharacterCount = 0
        saveConversation()
    }

    /// 把某条消息存进长期记忆，返回是否新增成功（重复内容会被忽略）。
    @discardableResult
    func remember(_ message: ChatMessage) -> Bool {
        memoryStore.addManual(message.content)
    }

    // MARK: 自动记忆

    private func runAutoMemoryExtraction() {
        guard memoryStore.autoExtractEnabled, engine.isModelLoaded else { return }

        let turns = buildTurns(excludingLast: false)
        guard let lastUser = turns.last(where: { $0.role == "user" }), lastUser.content.count >= 4 else { return }

        let existing = memoryStore.items.map { $0.text }
        let extractor = memoryExtractor

        Task { [weak self] in
            let found = await extractor.extract(recentTurns: turns, existing: existing)
            guard let self, !found.isEmpty else { return }
            var added = 0
            for text in found {
                if self.memoryStore.addExtracted(text) { added += 1 }
            }
            if added > 0 {
                self.statusText = "自动记住 \(added) 条新信息（共 \(self.memoryStore.enabledCount) 条）"
            }
        }
    }

    // MARK: 会话持久化

    private func saveConversation() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(messages) else { return }
        try? data.write(to: conversationURL, options: .atomic)
    }

    private func loadConversation() {
        guard let data = try? Data(contentsOf: conversationURL),
              let decoded = try? JSONDecoder().decode([ChatMessage].self, from: data) else { return }
        messages = decoded
        statusText = decoded.isEmpty ? "尚未加载 .gguf 模型" : "已恢复上次会话（\(decoded.count) 条）"
    }

    private func finishGeneration(at index: Int, query: String, usedSearch: Bool, allowFallback: Bool) {
        isGenerating = false
        generationTask = nil
        saveConversation()

        // 它自己说「我不知道 / 无法获取最新信息」→ 联网搜一次，清空重答（只重试一次）
        if allowFallback, !usedSearch, searchSettings.autoSearchEnabled,
           index < messages.count, messages[index].role == .assistant,
           SearchHeuristics.looksLikeRefusal(messages[index].content) {
            messages[index].content = ""
            generatedCharacterCount = 0
            beginReply(at: index, query: query, searchFirst: true, allowFallback: false)
            return
        }

        // 回答结束后，后台抽一次「值得记住的用户信息」，不阻塞界面
        if index < messages.count, messages[index].role == .assistant, !messages[index].content.isEmpty {
            runAutoMemoryExtraction()
        }
        if index < messages.count, messages[index].content.isEmpty {
            messages[index].content = "（没有生成内容，可尝试重新发送）"
        }
        if let start = generationStartDate {
            let seconds = Date().timeIntervalSince(start)
            let cps = seconds > 0.2 ? Double(generatedCharacterCount) / seconds : 0
            statusText = String(format: "生成完成 · %.1f 字/秒", cps)
            generationStartDate = nil
        }
    }

    /// 组装送给模型的对话；按字符数截断历史，引擎还会再按 token 截断一次。
    private func buildTurns(excludingLast: Bool, webContext: String = "") -> [ChatTurn] {
        let source = excludingLast ? Array(messages.dropLast()) : messages
        let query = source.last(where: { $0.role == .user })?.content ?? ""

        var turns: [ChatTurn] = []
        // 只注入与这轮问题相关的记忆，不是把所有记忆一股脑塞进去
        var prompt = systemPrompt + memoryStore.promptFragment(for: query)
        if !webContext.isEmpty {
            prompt += "\n\n" + webContext
        }
        if !prompt.isEmpty {
            turns.append(.system(prompt))
        }
        // 有联网资料时把历史压短，给检索块留出上下文
        let characterBudget = webContext.isEmpty ? 6000 : 700
        var accumulated = 0
        var recent: [ChatMessage] = []

        for message in source.reversed() {
            accumulated += message.content.count
            if accumulated > characterBudget && !recent.isEmpty { break }
            recent.append(message)
        }

        for message in recent.reversed() {
            switch message.role {
            case .user: turns.append(.user(message.content))
            case .assistant: turns.append(.assistant(message.content))
            }
        }
        return turns
    }
}
