import Foundation

// MARK: - 模型清单

struct ModelDescriptor: Identifiable, Hashable {
    let id: String
    let displayName: String
    let repoId: String
    let fileName: String
    let approxBytes: Int64
    let note: String

    var resolveURL: URL? {
        HFModelDownloadManager.huggingFaceResolveURL(repoId: repoId, fileName: fileName)
    }

    var formattedSize: String {
        String(format: "约 %.2f GB", Double(approxBytes) / 1_073_741_824)
    }

    static let all: [ModelDescriptor] = [
        ModelDescriptor(
            id: "qwen2.5-0.5b-q4_k_m",
            displayName: "Qwen2.5 0.5B",
            repoId: "Qwen/Qwen2.5-0.5B-Instruct-GGUF",
            fileName: "qwen2.5-0.5b-instruct-q4_k_m.gguf",
            approxBytes: 398_000_000,
            note: "最省内存，老机型/2GB 可用内存优先"
        ),
        ModelDescriptor(
            id: "qwen2.5-1.5b-q4_k_m",
            displayName: "Qwen2.5 1.5B",
            repoId: "Qwen/Qwen2.5-1.5B-Instruct-GGUF",
            fileName: "qwen2.5-1.5b-instruct-q4_k_m.gguf",
            approxBytes: 1_120_000_000,
            note: "效果与速度的平衡，建议 iPhone 12 及以后"
        ),
        ModelDescriptor(
            id: "qwen2.5-3b-q4_k_m",
            displayName: "Qwen2.5 3B",
            repoId: "Qwen/Qwen2.5-3B-Instruct-GGUF",
            fileName: "qwen2.5-3b-instruct-q4_k_m.gguf",
            approxBytes: 1_930_000_000,
            note: "更聪明但更吃内存，需要 6GB+ 运存"
        )
    ]
}
