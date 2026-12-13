import Foundation
import Observation
import os

@MainActor
@Observable
final class ModelManager {
    private(set) var models: [LocalModel] = []
    var selectedModelID: UUID?
    var errorMessage: String?
    var statusMessage: String?
    var isDownloading = false
    var downloadProgress: Double = 0

    static let builtinURL = "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/qwen2.5-0.5b-instruct-q4_k_m.gguf"
    static let builtinName = "qwen2.5-0.5b-instruct-q4_k_m.gguf"
    private let logger = Logger(subsystem:"com.local.LocalLLMApp", category:"ModelManager")

    static func modelsDir() -> URL {
        let d = FileManager.default.urls(for:.documentDirectory, in:.userDomainMask)[0]
            .appendingPathComponent("models", isDirectory:true)
        try? FileManager.default.createDirectory(at:d, withIntermediateDirectories:true)
        return d
    }

    init() { scan(); if models.isEmpty { downloadBuiltin() } }

    func scan() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.modelsDir(), includingPropertiesForKeys:[.fileSizeKey])) ?? []
        var found: [LocalModel] = []
        for u in files where u.pathExtension.lowercased()=="gguf" {
            let sz = (try? u.resourceValues(forKeys:[.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            found.append(LocalModel(id: UUID(), name:u.lastPathComponent, url:u, size:sz, importedAt:Date()))
        }
        found.sort { $0.name < $1.name }
        models = found
        if selectedModelID == nil { selectedModelID = models.first?.id }
        logger.info("scan found \(found.count) models")
    }

    var selectedModel: LocalModel? { guard let id=selectedModelID else {return nil}; return models.first{ $0.id==id } }

    func downloadBuiltin() {
        guard !isDownloading else { return }
        let dest = Self.modelsDir().appendingPathComponent(Self.builtinName)
        if FileManager.default.fileExists(atPath:dest.path) { scan(); selectedModelID = models.first(where:{$0.name==Self.builtinName})?.id; return }
        guard let url = URL(string: Self.builtinURL) else { errorMessage="下载地址无效"; return }
        isDownloading = true; downloadProgress = 0
        statusMessage = "正在下载 Qwen2.5-0.5B（约 380MB）…"
        let session = URLSession(configuration:.default, delegate:DLDelegate(self), delegateQueue:nil)
        let task = session.downloadTask(with:url) { [weak self] tmp, resp, err in
            Task { @MainActor in
                guard let self else {return}
                self.isDownloading = false
                if let err { self.errorMessage="下载失败：\(err.localizedDescription)"; self.statusMessage=nil; return }
                guard let tmp else { self.errorMessage="下载失败：无文件"; return }
                do {
                    if FileManager.default.fileExists(atPath:dest.path) { try FileManager.default.removeItem(at:dest) }
                    try FileManager.default.moveItem(at:tmp, to:dest)
                    self.scan()
                    self.selectedModelID = self.models.first(where:{$0.name==Self.builtinName})?.id
                    self.statusMessage = "下载完成，模型已就绪"
                } catch { self.errorMessage="保存失败：\(error.localizedDescription)" }
            }
        }
        task.resume()
    }
    func removeModel(_ m: LocalModel) {
        models.removeAll{$0.id==m.id}
        if selectedModelID==m.id { selectedModelID=models.first?.id }
        try? FileManager.default.removeItem(at:m.url)
    }
    static func fmt(_ b: Int64)->String { ByteCountFormatter.string(fromByteCount:b, countStyle:.file) }
}

private final class DLDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var m: ModelManager?
    init(_ m: ModelManager) { self.m=m }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask,
                    didWriteData w: Int64, totalBytesWritten tw: Int64, totalBytesExpected te: Int64) {
        let p = te>0 ? Double(tw)/Double(te) : 0
        Task { @MainActor [weak self] in
            self?.m?.downloadProgress = p
            self?.m?.statusMessage = String(format:"下载中 %.0f / %.0f MB（%.0f%%）", Double(tw)/1048576, Double(te)/1048576, p*100)
        }
    }
    func urlSession(_ s:URLSession, downloadTask t:URLSessionDownloadTask, didFinishDownloadingTo l:URL) {}
}
