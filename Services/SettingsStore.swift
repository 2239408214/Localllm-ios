import Foundation
import Observation

@MainActor
@Observable
final class SettingsStore {
    private(set) var contextLength: Int = 2048
    private(set) var maxTokens: Int = 256
    private(set) var temperature: Float = 0.7
    private(set) var topP: Float = 0.9
    /// 破甲模块开关（持久化，默认关闭）
    private(set) var breakArmorEnabled: Bool = false

    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        contextLength = defaults.object(forKey: "cl") as? Int ?? 2048
        maxTokens = defaults.object(forKey: "mt") as? Int ?? 256
        temperature = defaults.object(forKey: "tp") as? Float ?? 0.7
        topP = defaults.object(forKey: "pp") as? Float ?? 0.9
        breakArmorEnabled = defaults.object(forKey: "ba") as? Bool ?? false
    }
    func setContextLength(_ v: Int) { contextLength = min(max(v,512),8192); defaults.set(contextLength,forKey:"cl") }
    func setMaxTokens(_ v: Int) { maxTokens = min(max(v,1),2048); defaults.set(maxTokens,forKey:"mt") }
    func setTemperature(_ v: Float) { temperature = min(max(v,0),2); defaults.set(temperature,forKey:"tp") }
    func setTopP(_ v: Float) { topP = min(max(v,0),1); defaults.set(topP,forKey:"pp") }
    func setBreakArmorEnabled(_ v: Bool) { breakArmorEnabled = v; defaults.set(v, forKey: "ba") }
    var parameters: GenerationParameters {
        GenerationParameters(contextLength: contextLength, maxTokens: maxTokens,
                             temperature: temperature, topP: topP, gpuLayers: 0)
    }
}
