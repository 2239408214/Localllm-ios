import SwiftUI

@main
struct LocalLLMApp: App {
    init() {
        // v2 最小推理测试：启动跑一次，日志写 Documents/v2_minimal.log
        DispatchQueue.global(qos: .userInitiated).async {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let dir = docs.appendingPathComponent("models", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let ggufs = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "gguf" }
            var log = "v2 test @ \(Date())\nmodels=\(ggufs.count)\n"
            if let m = ggufs.first {
                let bridge = LlamaBridge()
                log += bridge.runMinimalTest(withModelPath: m.path) + "\nOUTPUT=\(bridge.lastOutput)\n"
            } else {
                log += "没有 .gguf，请把模型放入 Documents/models\n"
            }
            try? log.write(to: docs.appendingPathComponent("v2_minimal.log"), atomically: true, encoding: .utf8)
            print(log)
        }
    }
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 16) {
                Image(systemName: "cpu").font(.system(size: 48)).foregroundStyle(.blue)
                Text("LocalLLM v2").font(.title.bold())
                Text("最小推理测试：启动自动运行\n结果见「文件」App → LocalLLM → v2_minimal.log")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding()
        }
    }
}
