import Combine
import CryptoKit
import Foundation

// MARK: - 状态与错误

struct DownloadProgressInfo: Equatable {
    var fractionCompleted: Double = 0
    var writtenBytes: Int64 = 0
    var totalBytes: Int64 = -1
    var bytesPerSecond: Double = 0
    var estimatedSecondsRemaining: TimeInterval? = nil

    var formattedProgressText: String {
        let writtenMB = Double(writtenBytes) / 1_048_576
        if totalBytes > 0 {
            let totalMB = Double(totalBytes) / 1_048_576
            let percent = Int((fractionCompleted * 100).rounded())
            return String(format: "%.1f / %.1f MB (%d%%)", writtenMB, totalMB, percent)
        }
        return String(format: "%.1f MB 已下载", writtenMB)
    }

    var formattedSpeedText: String {
        bytesPerSecond > 0 ? String(format: "%.1f MB/s", bytesPerSecond / 1_048_576) : ""
    }
}

enum ModelDownloadState: Equatable {
    case idle
    case downloading(DownloadProgressInfo)
    case paused(hasResumeData: Bool, writtenBytes: Int64)
    case verifying
    case completed(URL)
    case failed(String)
}

enum ModelDownloadError: LocalizedError {
    case invalidURL
    case badHTTPStatus(Int)
    case missingDestination
    case checksumMismatch(expected: String, actual: String)
    case invalidGGUFHeader
    case notEnoughDiskSpace(required: Int64, available: Int64)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Hugging Face 模型下载地址无效"
        case .badHTTPStatus(let code):
            return "下载请求失败，HTTP 状态码：\(code)"
        case .missingDestination:
            return "无法定位本地模型保存目录"
        case .checksumMismatch(let expected, let actual):
            return "文件 SHA-256 校验不匹配（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）"
        case .invalidGGUFHeader:
            return "下载的文件不是有效的 GGUF 格式（缺少 GGUF 魔数）"
        case .notEnoughDiskSpace(let required, let available):
            return String(
                format: "存储空间不足：需要约 %.2f GB，可用约 %.2f GB",
                Double(required) / 1_073_741_824,
                Double(available) / 1_073_741_824
            )
        }
    }
}

// MARK: - 下载管理器

@MainActor
final class HFModelDownloadManager: NSObject, ObservableObject {
    @Published private(set) var state: ModelDownloadState = .idle

    var completedModelURL: URL? {
        if case .completed(let url) = state { return url }
        return nil
    }

    private let proxy: DownloadDelegateProxy
    private let session: URLSession

    private var downloadTask: URLSessionDownloadTask?
    private var currentRemoteURL: URL?
    private var currentDestinationURL: URL?
    private var currentResumeDataURL: URL?
    private var expectedSHA256: String?

    override init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 6
        configuration.httpMaximumConnectionsPerHost = 2
        // 允许蜂窝网络，否则大模型下载在部分网络下会静默卡住
        configuration.allowsCellularAccess = true
        configuration.waitsForConnectivity = true

        let proxy = DownloadDelegateProxy()
        self.proxy = proxy
        self.session = URLSession(
            configuration: configuration,
            delegate: proxy,
            delegateQueue: DownloadDelegateProxy.delegateQueue
        )
        super.init()
        proxy.owner = self
    }

    nonisolated static func huggingFaceResolveURL(repoId: String, fileName: String, revision: String = "main") -> URL? {
        let encodedPath = fileName
            .split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        let urlString = "https://huggingface.co/\(repoId)/resolve/\(revision)/\(encodedPath)?download=true"
        return URL(string: urlString)
    }

    nonisolated static func availableDiskSpace(for directory: URL) -> Int64? {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: 控制

    func startDownload(
        from remoteURL: URL,
        saveTo destinationURL: URL,
        expectedSHA256: String? = nil,
        forceRestart: Bool = false
    ) {
        cancelCurrentTask()

        self.currentRemoteURL = remoteURL
        self.currentDestinationURL = destinationURL
        self.expectedSHA256 = expectedSHA256?.lowercased()

        let resumeURL = Self.resumeDataFileURL(for: destinationURL)
        self.currentResumeDataURL = resumeURL

        if forceRestart {
            Self.removeIfExists(resumeURL)
            Self.removeIfExists(destinationURL)
        }

        if FileManager.default.fileExists(atPath: destinationURL.path), !forceRestart {
            verifyDownloadedFile(at: destinationURL)
            return
        }

        proxy.resetSpeedTracking()
        proxy.prepare(destinationURL: destinationURL, resumeDataURL: resumeURL)

        if let resumeData = try? Data(contentsOf: resumeURL), !resumeData.isEmpty {
            let task = session.downloadTask(withResumeData: resumeData)
            downloadTask = task
            state = .downloading(DownloadProgressInfo())
            task.resume()
        } else {
            var request = URLRequest(url: remoteURL)
            request.setValue("ios-local-llm-downloader/1.0", forHTTPHeaderField: "User-Agent")
            let task = session.downloadTask(with: request)
            downloadTask = task
            state = .downloading(DownloadProgressInfo())
            task.resume()
        }
    }

    func pauseDownload() {
        guard let task = downloadTask else { return }
        let resumeURL = currentResumeDataURL
        let writtenBytes: Int64 = {
            if case .downloading(let info) = state { return info.writtenBytes }
            return 0
        }()

        downloadTask = nil
        // 取消时顺带拿到 resumeData，写到缓存目录，下次继续。
        task.cancel(byProducingResumeData: { data in
            var saved = false
            if let data, !data.isEmpty, let resumeURL {
                do {
                    try data.write(to: resumeURL, options: .atomic)
                    saved = true
                } catch {
                    saved = false
                }
            }
            let resumeAvailable = saved
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .completed = self.state { return }
                self.state = .paused(hasResumeData: resumeAvailable, writtenBytes: writtenBytes)
            }
        })
    }

    func resumeDownload() {
        guard let remoteURL = currentRemoteURL, let destinationURL = currentDestinationURL else { return }
        startDownload(
            from: remoteURL,
            saveTo: destinationURL,
            expectedSHA256: expectedSHA256,
            forceRestart: false
        )
    }

    func cancelAndCleanup() {
        cancelCurrentTask()
        if let resumeURL = currentResumeDataURL { Self.removeIfExists(resumeURL) }
        if let destinationURL = currentDestinationURL { Self.removeIfExists(destinationURL) }
        proxy.prepare(destinationURL: nil, resumeDataURL: nil)
        state = .idle
    }

    func handleDidEnterBackground() {
        // iOS 的后台下载需要 background URLSession + 额外的后台会话配置；
        // 这里退化为「暂停 + 保留 resumeData」，用户体验上等价于可断点续传的暂停。
        if case .downloading = state {
            pauseDownload()
        }
    }

    // MARK: 回调入口（由 DownloadDelegateProxy 在后台线程转投到主线程）

    fileprivate func handleProgress(_ info: DownloadProgressInfo) {
        if case .verifying = state { return }
        state = .downloading(info)
    }

    fileprivate func handleFinishedFile(at destinationURL: URL) {
        downloadTask = nil
        verifyDownloadedFile(at: destinationURL)
    }

    fileprivate func handleFailure(_ message: String) {
        downloadTask = nil
        state = .failed(message)
    }

    fileprivate func handlePausedWithResumeData(_ saved: Bool, writtenBytes: Int64, message: String?) {
        downloadTask = nil
        if saved {
            state = .paused(hasResumeData: true, writtenBytes: writtenBytes)
        } else {
            state = .failed(message ?? "下载中断")
        }
    }

    fileprivate var currentWrittenBytes: Int64 {
        if case .downloading(let info) = state { return info.writtenBytes }
        return 0
    }

    // MARK: 私有

    private func cancelCurrentTask() {
        if let task = downloadTask {
            downloadTask = nil
            task.cancel()
        }
    }

    private func verifyDownloadedFile(at fileURL: URL) {
        state = .verifying
        let expectedHash = expectedSHA256
        let resumeURL = currentResumeDataURL

        Task.detached(priority: .utility) { [weak self] in
            do {
                try Self.validateGGUFHeader(at: fileURL)
                if let expectedHash, !expectedHash.isEmpty {
                    let actual = try Self.sha256Hex(of: fileURL)
                    guard actual == expectedHash else {
                        try? FileManager.default.removeItem(at: fileURL)
                        throw ModelDownloadError.checksumMismatch(expected: expectedHash, actual: actual)
                    }
                }
                if let resumeURL { Self.removeIfExists(resumeURL) }
                await MainActor.run {
                    guard let self else { return }
                    self.state = .completed(fileURL)
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
    }

    nonisolated private static func resumeDataFileURL(for destinationURL: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let digest = Data(destinationURL.path.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return caches.appendingPathComponent("hf_resume_\(digest.prefix(80)).data")
    }

    nonisolated private static func removeIfExists(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    nonisolated private static func validateGGUFHeader(at fileURL: URL) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 4) ?? Data()
        guard header.count == 4, String(data: header, encoding: .ascii) == "GGUF" else {
            throw ModelDownloadError.invalidGGUFHeader
        }
    }

    /// 分块算 SHA-256，避免 1GB 模型整个读进内存。
    nonisolated private static func sha256Hex(of fileURL: URL) throws -> String {
        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let chunkSize = 4 << 20
        while autoreleasepool(invoking: { () -> Bool in
            guard let data = try? handle.read(upToCount: chunkSize), !data.isEmpty else { return false }
            hasher.update(data: data)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - URLSession 代理

/// 独立于 @MainActor 管理器的代理对象：
/// 1. 下载完成的临时文件必须在回调返回前就搬走，否则会被 URLSession 删除；
/// 2. 进度/速度计算留在后台线程，只把结果投到主线程。
final class DownloadDelegateProxy: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let delegateQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        queue.name = "com.example.localllmdemo.download-delegate"
        return queue
    }()

    weak var owner: HFModelDownloadManager?

    private let lock = NSLock()
    private var destinationURL: URL?
    private var resumeDataURL: URL?

    private var lastSampleTime: Date?
    private var lastSampleBytes: Int64 = 0
    private var smoothedSpeed: Double = 0

    func prepare(destinationURL: URL?, resumeDataURL: URL?) {
        lock.lock()
        self.destinationURL = destinationURL
        self.resumeDataURL = resumeDataURL
        lock.unlock()
    }

    private var currentDestination: URL? {
        lock.lock(); defer { lock.unlock() }
        return destinationURL
    }

    private var currentResumeDataURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return resumeDataURL
    }

    func resetSpeedTracking() {
        lock.lock()
        lastSampleTime = nil
        lastSampleBytes = 0
        smoothedSpeed = 0
        lock.unlock()
    }

    // MARK: 进度

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        lock.lock()
        var speed = smoothedSpeed
        if let lastTime = lastSampleTime {
            let elapsed = now.timeIntervalSince(lastTime)
            if elapsed >= 0.25 {
                let delta = max(0, totalBytesWritten - lastSampleBytes)
                let instant = Double(delta) / elapsed
                speed = speed == 0 ? instant : (speed * 0.7 + instant * 0.3)
                smoothedSpeed = speed
                lastSampleTime = now
                lastSampleBytes = totalBytesWritten
            }
        } else {
            lastSampleTime = now
            lastSampleBytes = totalBytesWritten
        }
        lock.unlock()

        let fraction: Double = totalBytesExpectedToWrite > 0
            ? min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            : 0
        let remaining: TimeInterval? = totalBytesExpectedToWrite > totalBytesWritten && speed > 1024
            ? Double(totalBytesExpectedToWrite - totalBytesWritten) / speed
            : nil

        let info = DownloadProgressInfo(
            fractionCompleted: fraction,
            writtenBytes: totalBytesWritten,
            totalBytes: totalBytesExpectedToWrite,
            bytesPerSecond: speed,
            estimatedSecondsRemaining: remaining
        )

        Task { @MainActor [weak self] in
            self?.owner?.handleProgress(info)
        }
    }

    // MARK: 完成

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let destination = currentDestination else {
            let message = ModelDownloadError.missingDestination.localizedDescription
            Task { @MainActor [weak self] in self?.owner?.handleFailure(message) }
            return
        }

        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let message = ModelDownloadError.badHTTPStatus(http.statusCode).localizedDescription
            Task { @MainActor [weak self] in self?.owner?.handleFailure(message) }
            return
        }

        do {
            let parent = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            let message = "保存模型文件失败：\(error.localizedDescription)"
            Task { @MainActor [weak self] in self?.owner?.handleFailure(message) }
            return
        }

        Task { @MainActor [weak self] in
            self?.owner?.handleFinishedFile(at: destination)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }

        let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let writtenBytes = task.countOfBytesReceived
        let resumeURL = currentResumeDataURL

        var saved = false
        if let resumeData, !resumeData.isEmpty, let resumeURL {
            saved = (try? resumeData.write(to: resumeURL, options: .atomic)) != nil
        }

        let message = error.localizedDescription
        let didSave = saved
        Task { @MainActor [weak self] in
            self?.owner?.handlePausedWithResumeData(didSave, writtenBytes: writtenBytes, message: message)
        }
    }
}
