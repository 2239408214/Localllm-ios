import Foundation
import Observation

@MainActor
@Observable
final class AppDependencies {
    let bridge = LlamaBridge()
    let modelManager = ModelManager()
    let settings = SettingsStore()
    var memory: MemoryViewModel?
    private(set) var isLoaded = false
    private(set) var loadedModelID: UUID?
    private(set) var autoLoadStatus: String?

    private let lastModelPathKey = "last_loaded_model_path"
    /// 关键：所有 llama.cpp 调用必须串行，避免 load/unload/generate 并发访问同一 C 指针导致崩溃。
    private let llamaQueue = DispatchQueue(label: "com.local.llama.serial", qos: .userInitiated)

    func loadModel(_ m: LocalModel) async {
        let p = settings.parameters
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool,Never>) in
            llamaQueue.async {
                let r = self.bridge.loadModel(atPath: m.url.path, contextLength:Int32(p.contextLength))
                c.resume(returning:r)
            }
        }
        isLoaded = ok
        loadedModelID = ok ? m.id : nil
        if ok {
            UserDefaults.standard.set(m.url.path, forKey: lastModelPathKey)
            autoLoadStatus = "已加载：\(m.name)"
        }
    }

    func unload() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void,Never>) in
            llamaQueue.async {
                self.bridge.unload()
                c.resume()
            }
        }
        isLoaded = false; loadedModelID = nil
    }

    func autoLoadLastModel() async {
        guard !isLoaded,
              let path = UserDefaults.standard.string(forKey: lastModelPathKey),
              FileManager.default.fileExists(atPath: path) else { return }
        autoLoadStatus = "正在自动加载上次的模型…"
        let p = settings.parameters
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool,Never>) in
            llamaQueue.async {
                let r = self.bridge.loadModel(atPath: path, contextLength:Int32(p.contextLength))
                c.resume(returning:r)
            }
        }
        isLoaded = ok
        if ok {
            loadedModelID = modelManager.models.first(where: { $0.url.path == path })?.id
            autoLoadStatus = "已自动加载上次的模型"
        } else {
            autoLoadStatus = "自动加载失败，请到模型页手动加载"
        }
    }

    /// generate 也走同一个串行队列（由 ChatViewModel 调用）。
    func generate(prompt: String, parameters: GenerationParameters,
                  onToken: @escaping @Sendable (String) -> Void,
                  cancelCheck: @escaping @Sendable () -> Bool) async -> Result<String, Error> {
        let bridge = self.bridge
        return await withCheckedContinuation { (c: CheckedContinuation<Result<String,Error>,Never>) in
            llamaQueue.async {
                do {
                    let out = try bridge.generate(withPrompt: prompt,
                        maxTokens: Int32(parameters.maxTokens),
                        temperature: parameters.temperature, topP: parameters.topP,
                        onToken: onToken, cancelCheck: cancelCheck)
                    c.resume(returning: .success(out ?? ""))
                } catch let e as NSError {
                    c.resume(returning: .failure(e))
                }
            }
        }
    }
}
