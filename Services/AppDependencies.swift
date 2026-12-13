import Foundation
import Observation

@MainActor
@Observable
final class AppDependencies {
    let bridge = LlamaBridge()
    let modelManager = ModelManager()
    let settings = SettingsStore()
    private(set) var isLoaded = false
    private(set) var loadedModelID: UUID?
    private(set) var autoLoadStatus: String?

    private let lastModelPathKey = "last_loaded_model_path"

    func loadModel(_ m: LocalModel) async {
        let p = settings.parameters
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool,Never>) in
            DispatchQueue.global(qos:.userInitiated).async {
                let r = self.bridge.loadModel(atPath: m.url.path, contextLength:Int32(p.contextLength))
                c.resume(returning:r)
            }
        }
        isLoaded = ok
        loadedModelID = ok ? m.id : nil
        if ok {
            // 记住上次成功加载的模型路径，供下次启动自动加载
            UserDefaults.standard.set(m.url.path, forKey: lastModelPathKey)
            autoLoadStatus = "已加载：\(m.name)"
        }
    }

    func unload() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void,Never>) in
            DispatchQueue.global(qos:.userInitiated).async { self.bridge.unload(); c.resume() }
        }
        isLoaded = false; loadedModelID = nil
    }

    /// App 启动时调用：若上次模型文件仍存在则自动加载。
    func autoLoadLastModel() async {
        guard !isLoaded,
              let path = UserDefaults.standard.string(forKey: lastModelPathKey),
              FileManager.default.fileExists(atPath: path) else { return }
        autoLoadStatus = "正在自动加载上次的模型…"
        let p = settings.parameters
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool,Never>) in
            DispatchQueue.global(qos:.userInitiated).async {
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
}
