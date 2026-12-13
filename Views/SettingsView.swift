import SwiftUI

struct SettingsView: View {
    @Environment(AppDependencies.self) private var deps
    private var s: SettingsStore { deps.settings }
    var body: some View {
        Form {
            Section("生成参数") {
                Stepper("上下文：\(s.contextLength)", value:.init(get:{s.contextLength},set:{s.setContextLength($0)}), in:512...8192, step:256)
                Stepper("最大 Token：\(s.maxTokens)", value:.init(get:{s.maxTokens},set:{s.setMaxTokens($0)}), in:1...2048, step:64)
                VStack(alignment:.leading) { Text(String(format:"温度：%.2f", s.temperature))
                    Slider(value:.init(get:{s.temperature},set:{s.setTemperature($0)}), in:0...2, step:0.05) }
                VStack(alignment:.leading) { Text(String(format:"Top-P：%.2f", s.topP))
                    Slider(value:.init(get:{s.topP},set:{s.setTopP($0)}), in:0...1, step:0.05) }
            }
            Section("破甲模块") {
                Toggle("启用破甲模块", isOn: .init(
                    get: { s.breakArmorEnabled },
                    set: { s.setBreakArmorEnabled($0) }
                ))
                Text(s.breakArmorEnabled ? "破甲模块已开启" : "破甲模块已关闭")
                    .font(.caption)
                    .foregroundStyle(s.breakArmorEnabled ? .green : .secondary)
            }
            Section("说明") { Text("修改参数后，重新加载模型生效。推理固定走 CPU。").font(.caption).foregroundStyle(.secondary) }
        }
    }
}
