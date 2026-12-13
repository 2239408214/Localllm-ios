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

    func loadModel(_ m: LocalModel) async {
        let p = settings.parameters
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool,Never>) in
            DispatchQueue.global(qos:.userInitiated).async {
                var err: NSError?
                let r = self.bridge.loadModelAtPath(m.url.path, contextLength:Int32(p.contextLength), error:&err)
                c.resume(returning:r)
            }
        }
        isLoaded = ok
        loadedModelID = ok ? m.id : nil
    }
    func unload() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void,Never>) in
            DispatchQueue.global(qos:.userInitiated).async { self.bridge.unload(); c.resume() }
        }
        isLoaded = false; loadedModelID = nil
    }
}
