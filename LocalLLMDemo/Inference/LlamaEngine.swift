import Foundation
import LlamaSwift

// MARK: - 公共类型

struct ChatTurn: Sendable, Equatable {
    var role: String      // "system" | "user" | "assistant"
    var content: String

    init(role: String, content: String) {
        self.role = role
        self.content = content
    }

    static func system(_ text: String) -> ChatTurn { .init(role: "system", content: text) }
    static func user(_ text: String) -> ChatTurn { .init(role: "user", content: text) }
    static func assistant(_ text: String) -> ChatTurn { .init(role: "assistant", content: text) }
}

struct SamplingConfig: Sendable {
    var temperature: Float = 0.7
    var topK: Int32 = 40
    var topP: Float = 0.95
    var repeatPenalty: Float = 1.1
    var repeatLastN: Int32 = 64
    var seed: UInt32 = 0xFFFF_FFFF

    static let `default` = SamplingConfig()
}

enum LlamaEngineError: LocalizedError {
    case modelFileMissing(String)
    case modelTooLargeForDevice(modelBytes: Int64, physicalMemory: Int64)
    case modelLoadFailed(String)
    case contextCreationFailed
    case modelNotLoaded
    case tokenizationFailed
    case decodeFailed(code: Int32, promptTokens: Int, contextSize: Int32)

    var errorDescription: String? {
        switch self {
        case .modelFileMissing(let path):
            return "未找到模型文件：\(path)"
        case .modelTooLargeForDevice(let modelBytes, let mem):
            let m = Double(modelBytes) / 1_073_741_824
            let total = Double(mem) / 1_073_741_824
            return String(format: "模型约 %.2f GB，本机内存约 %.0f GB，加载后很可能被系统杀掉，请换更小的量化文件", m, total)
        case .modelLoadFailed(let name):
            return "加载 GGUF 模型失败（\(name)）。请确认文件完整、是 GGUF 格式，且当前设备有足够可用内存"
        case .contextCreationFailed:
            return "创建 llama_context 失败，请尝试减小 n_ctx（例如 1024）或换用更小的模型"
        case .modelNotLoaded:
            return "尚未加载模型"
        case .tokenizationFailed:
            return "提示词分词失败"
        case .decodeFailed(let code, let promptTokens, let contextSize):
            return "推理失败：llama_decode 返回 \(code)（prompt \(promptTokens) tokens，上下文上限 \(contextSize)）"
        }
    }
}

// MARK: - 取消标记

/// 生成在串行队列上同步执行，用这个标记承接 AsyncThrowingStream 的取消。
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
}

// MARK: - 引擎

/// 对 llama.cpp C API 的薄封装。
/// 所有 llama_* 调用都发生在同一条串行队列上，因此 `model` / `context` 指针只会被一个线程访问。
final class LlamaEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.example.localllmdemo.inference", qos: .userInitiated)

    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var nCtx: Int32 = 0
    private var nBatch: Int32 = 0
    private var backendInitialized = false

    init() {
        llama_backend_init()
        backendInitialized = true
    }

    deinit {
        // 生成流程持强引用 self，因此 deinit 时不会有正在跑的推理。
        freeLocked()
        if backendInitialized {
            llama_backend_free()
        }
    }

    var isModelLoaded: Bool { model != nil && context != nil }

    var modelDescription: String {
        queue.sync {
            guard let model else { return "未加载模型" }
            var buf = [CChar](repeating: 0, count: 256)
            let n = llama_model_desc(model, &buf, buf.count)
            guard n > 0 else { return "未知模型" }
            return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    /// 当前上下文的 token 上限。
    var contextSize: Int32 { queue.sync { nCtx } }

    // MARK: 加载 / 卸载

    func loadModel(at url: URL, contextSize: Int32 = 2048, gpuLayers: Int32 = 99) throws {
        try queue.sync {
            try self.loadLocked(at: url, contextSize: contextSize, gpuLayers: gpuLayers)
        }
    }

    func unloadModel() {
        queue.sync { self.freeLocked() }
    }

    private func freeLocked() {
        if let ctx = context {
            llama_free(ctx)
            context = nil
        }
        if let mdl = model {
            llama_model_free(mdl)
            model = nil
        }
        nCtx = 0
        nBatch = 0
    }

    private func loadLocked(at url: URL, contextSize: Int32, gpuLayers: Int32) throws {
        freeLocked()

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LlamaEngineError.modelFileMissing(url.path)
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let physicalMemory = Int64(ProcessInfo.processInfo.physicalMemory)
        if fileSize > 0, physicalMemory > 0, fileSize > physicalMemory * 6 / 10 {
            throw LlamaEngineError.modelTooLargeForDevice(modelBytes: fileSize, physicalMemory: physicalMemory)
        }

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = gpuLayers

        guard let loadedModel = llama_model_load_from_file(url.path, modelParams) else {
            throw LlamaEngineError.modelLoadFailed(url.lastPathComponent)
        }

        var contextParams = llama_context_default_params()
        let requestedCtx = max(512, contextSize)
        contextParams.n_ctx = UInt32(requestedCtx)
        contextParams.n_batch = 512
        contextParams.n_ubatch = 512
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let threads = Int32(max(2, min(6, cores > 2 ? cores - 1 : cores)))
        contextParams.n_threads = threads
        contextParams.n_threads_batch = threads

        guard let createdContext = llama_init_from_model(loadedModel, contextParams) else {
            llama_model_free(loadedModel)
            throw LlamaEngineError.contextCreationFailed
        }

        self.model = loadedModel
        self.context = createdContext
        self.nCtx = Int32(llama_n_ctx(createdContext))
        self.nBatch = Int32(max(1, contextParams.n_batch))

        // 空跑一次极小 batch，把 Metal / CPU 后端先预热，避免首条回复特别慢。
        warmupLocked()
    }

    private func warmupLocked() {
        guard let context, let model else { return }
        let vocab = llama_model_get_vocab(model)
        var tokens = [llama_token](repeating: 0, count: 2)
        let n = llama_tokenize(vocab, "hi", 2, &tokens, 2, true, false)
        guard n > 0 else { return }
        var batch = llama_batch_init(Int32(n), 0, 1)
        defer { llama_batch_free(batch) }
        fillBatch(&batch, tokens: Array(tokens.prefix(Int(n))), startPos: 0, logitsIndex: Int(n) - 1)
        _ = llama_decode(context, batch)
        // 清掉预热产生的 KV，避免污染第一轮对话
        llama_memory_clear(llama_get_memory(context), true)
    }

    // MARK: 生成

    func streamChat(
        messages: [ChatTurn],
        maxTokens: Int32 = 512,
        sampling: SamplingConfig = .default
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let flag = CancelFlag()
            continuation.onTermination = { _ in flag.cancel() }

            queue.async { [self] in
                do {
                    try generateLocked(
                        messages: messages,
                        maxTokens: maxTokens,
                        sampling: sampling,
                        flag: flag
                    ) { piece in
                        continuation.yield(piece)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func generateLocked(
        messages: [ChatTurn],
        maxTokens: Int32,
        sampling: SamplingConfig,
        flag: CancelFlag,
        emit: (String) -> Void
    ) throws {
        guard let model, let context else { throw LlamaEngineError.modelNotLoaded }
        let vocab = llama_model_get_vocab(model)

        // 每轮都从 position 0 重新喂完整 prompt，所以必须清掉上一轮的 KV 缓存；
        // 否则新 token 的 position 与残留缓存冲突，llama_decode 会返回 -1（invalid input batch）。
        llama_memory_clear(llama_get_memory(context), true)

        let prompt = buildPromptLocked(messages: messages)
        var promptTokens = try tokenizeLocked(prompt, vocab: vocab, addSpecial: true)

        // 给生成留出空间；超长时从前面截断（保留 BOS）。
        let budget = max(8, nCtx - max(1, min(maxTokens, nCtx / 2)) - 4)
        if promptTokens.count > Int(budget) {
            let bos = llama_vocab_bos(vocab)
            if promptTokens.first == bos, budget > 1 {
                promptTokens = [bos] + promptTokens.suffix(Int(budget) - 1)
            } else {
                promptTokens = Array(promptTokens.suffix(Int(budget)))
            }
        }
        guard !promptTokens.isEmpty else { throw LlamaEngineError.tokenizationFailed }

        var batch = llama_batch_init(nBatch, 0, 1)
        defer { llama_batch_free(batch) }

        // 1) 喂入 prompt，分块以适配 n_batch
        var consumed = 0
        while consumed < promptTokens.count {
            if flag.isCancelled || Task.isCancelled { return }
            let end = min(consumed + Int(nBatch), promptTokens.count)
            let chunk = Array(promptTokens[consumed..<end])
            let isLastChunk = end == promptTokens.count
            fillBatch(
                &batch,
                tokens: chunk,
                startPos: Int32(consumed),
                logitsIndex: isLastChunk ? chunk.count - 1 : nil
            )
            var rc = llama_decode(context, batch)
            if rc != 0, consumed == 0 {
                // 兜底：第一块失败时清一次 KV 再重试，排除残留状态导致的 invalid batch
                llama_memory_clear(llama_get_memory(context), true)
                rc = llama_decode(context, batch)
            }
            if rc != 0 {
                throw LlamaEngineError.decodeFailed(code: rc, promptTokens: promptTokens.count, contextSize: nCtx)
            }
            consumed = end
        }

        // 2) 采样链：重复惩罚 → top-k → top-p → 温度 → 分布采样
        var chainParams = llama_sampler_chain_default_params()
        guard let chain = llama_sampler_chain_init(chainParams) else {
            throw LlamaEngineError.decodeFailed(code: -1, promptTokens: 0, contextSize: nCtx)
        }
        defer { llama_sampler_free(chain) }

        let nVocab = llama_vocab_n_tokens(vocab)
        llama_sampler_chain_add(chain, llama_sampler_init_penalties(nVocab, sampling.repeatLastN, sampling.repeatPenalty, 0, 0))
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(sampling.topK))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(sampling.topP, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(max(0.01, sampling.temperature)))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(sampling.seed))

        // 3) 逐 token 采样 + 解码
        var decoder = UTF8StreamDecoder()
        var emitted = 0
        var nCur = Int32(promptTokens.count)
        let hardLimit = min(maxTokens, nCtx - nCur)

        while emitted < hardLimit {
            if flag.isCancelled || Task.isCancelled { break }

            let token = llama_sampler_sample(chain, context, -1)
            // EOS / EOT 等结束符由词表信息判断，不硬编码具体 token
            if token < 0 || llama_vocab_is_eog(vocab, token) { break }

            llama_sampler_accept(chain, token)

            if let text = decoder.push(pieceBytesLocked(token, vocab: vocab)) {
                emit(text)
            }
            emitted += 1

            if nCur + 1 >= nCtx { break }

            fillBatch(&batch, tokens: [token], startPos: nCur, logitsIndex: 0)
            let rc = llama_decode(context, batch)
            if rc != 0 {
                throw LlamaEngineError.decodeFailed(code: rc, promptTokens: promptTokens.count, contextSize: nCtx)
            }
            nCur += 1
        }

        if let tail = decoder.flush() {
            emit(tail)
        }
    }

    // MARK: C 互操作辅助

    private func fillBatch(_ batch: inout llama_batch, tokens: [llama_token], startPos: Int32, logitsIndex: Int?) {
        batch.n_tokens = Int32(tokens.count)
        for (i, token) in tokens.enumerated() {
            batch.token[i] = token
            batch.pos[i] = startPos + Int32(i)
            batch.n_seq_id[i] = 1
            if let seqIds = batch.seq_id, let ids = seqIds[i] {
                ids[0] = 0
            }
            batch.logits[i] = (logitsIndex == i) ? 1 : 0
        }
    }

    private func tokenizeLocked(_ text: String, vocab: OpaquePointer?, addSpecial: Bool) throws -> [llama_token] {
        guard let vocab else { throw LlamaEngineError.modelNotLoaded }
        let byteCount = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: max(8, Int(byteCount) + 32))
        var n = llama_tokenize(vocab, text, byteCount, &tokens, Int32(tokens.count), addSpecial, true)
        if n < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, text, byteCount, &tokens, Int32(tokens.count), addSpecial, true)
        }
        guard n > 0 else { throw LlamaEngineError.tokenizationFailed }
        return Array(tokens.prefix(Int(n)))
    }

    private func pieceBytesLocked(_ token: llama_token, vocab: OpaquePointer?) -> [UInt8] {
        guard let vocab else { return [] }
        var buffer = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if n < 0 {
            buffer = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        guard n > 0 else { return [] }
        return buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }
    }

    /// 用模型自带的 chat template 拼 prompt；模型没带模板时退回 ChatML 风格。
    private func buildPromptLocked(messages: [ChatTurn]) -> String {
        guard let model, !messages.isEmpty else { return Self.fallbackPrompt(messages) }
        let template = llama_model_chat_template(model, nil)

        var buffers: [UnsafeMutablePointer<CChar>] = []
        defer { buffers.forEach { free($0) } }

        var chat: [llama_chat_message] = []
        chat.reserveCapacity(messages.count)
        for message in messages {
            guard let role = strdup(message.role), let content = strdup(message.content) else { continue }
            buffers.append(role)
            buffers.append(content)
            chat.append(llama_chat_message(role: UnsafePointer(role), content: UnsafePointer(content)))
        }
        guard !chat.isEmpty else { return Self.fallbackPrompt(messages) }

        let characterCount = messages.reduce(0) { $0 + $1.content.count + $1.role.count }
        let initialCapacity = max(1024, characterCount * 4 + 512)
        var buffer = [CChar](repeating: 0, count: initialCapacity)

        var needed = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
        if Int(needed) > buffer.count, needed > 0 {
            buffer = [CChar](repeating: 0, count: Int(needed) + 1)
            needed = llama_chat_apply_template(template, chat, chat.count, true, &buffer, Int32(buffer.count))
        }
        guard needed > 0 else { return Self.fallbackPrompt(messages) }

        let bytes = buffer.prefix(Int(needed)).map { UInt8(bitPattern: $0) }
        let prompt = String(decoding: bytes, as: UTF8.self)
        return prompt.isEmpty ? Self.fallbackPrompt(messages) : prompt
    }

    private static func fallbackPrompt(_ messages: [ChatTurn]) -> String {
        guard !messages.isEmpty else { return "Assistant: " }
        let body = messages.map { message -> String in
            switch message.role {
            case "system": return "System: \(message.content)"
            case "assistant": return "Assistant: \(message.content)"
            default: return "User: \(message.content)"
            }
        }
        .joined(separator: "\n")
        return body + "\nAssistant: "
    }
}

// MARK: - UTF-8 增量解码

/// 一个 token 可能只对应半个多字节字符，所以按字节缓冲，凑齐后再交给 UI。
struct UTF8StreamDecoder {
    private var pending: [UInt8] = []

    mutating func push(_ bytes: [UInt8]) -> String? {
        guard !bytes.isEmpty else { return nil }
        pending.append(contentsOf: bytes)

        if let complete = String(bytes: pending, encoding: .utf8) {
            pending.removeAll(keepingCapacity: true)
            return complete
        }
        // 末尾可能是被截断的多字节序列，留到下一次再解。
        if pending.count > 4 {
            for drop in 1...3 where pending.count > drop {
                let head = Array(pending[0..<(pending.count - drop)])
                if let text = String(bytes: head, encoding: .utf8) {
                    pending = Array(pending[(pending.count - drop)...])
                    return text
                }
            }
            // 实在解不出来就宽松解码，避免吞字。
            let text = String(decoding: pending, as: UTF8.self)
            pending.removeAll(keepingCapacity: true)
            return text
        }
        return nil
    }

    mutating func flush() -> String? {
        guard !pending.isEmpty else { return nil }
        let text = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: true)
        return text.isEmpty ? nil : text
    }
}
