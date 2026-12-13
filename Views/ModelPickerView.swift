import SwiftUI

struct ModelPickerView: View {
    @Environment(AppDependencies.self) private var deps
    var body: some View {
        List {
            Section("状态") {
                HStack { Text("模型"); Spacer()
                    Text(deps.isLoaded ? "已加载" : "未加载").foregroundStyle(deps.isLoaded ? .green : .secondary) }
                if deps.modelManager.isDownloading {
                    ProgressView(value: deps.modelManager.downloadProgress)
                    Text(deps.modelManager.statusMessage ?? "下载中…").font(.caption)
                } else if let s = deps.modelManager.statusMessage { Text(s).font(.caption).foregroundStyle(.green) }
                if let e = deps.modelManager.errorMessage { Text(e).font(.caption).foregroundStyle(.red) }
            }
            Section("模型列表") {
                if deps.modelManager.models.isEmpty { Text("没有模型，正在下载…").foregroundStyle(.secondary) }
                ForEach(deps.modelManager.models) { m in
                    VStack(alignment:.leading, spacing:6) {
                        Text(m.name).font(.headline)
                        Text(ModelManager.fmt(m.size)).font(.caption).foregroundStyle(.secondary)
                        HStack(spacing:12) {
                            Button("选择") { deps.modelManager.selectedModelID=m.id }
                            Button("加载") { Task { if let sel=deps.modelManager.selectedModel { await deps.loadModel(sel) } } }
                            Button("卸载") { Task { await deps.unload() } }
                        }.font(.caption)
                    }.padding(.vertical,4)
                }
            }
            Section { Button("重新下载内置模型") { deps.modelManager.downloadBuiltin() } }
        }
    }
}
