import Foundation
import SwiftUI
import UIKit

@MainActor
struct ModelDownloadView: View {
    @ObservedObject var downloader: HFModelDownloadManager
    @ObservedObject var chatViewModel: ChatDemoViewModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedModelID: String = ModelDescriptor.all[1].id
    @State private var diskSpaceText: String = "—"
    @State private var alertMessage: String = ""
    @State private var showAlert = false

    private var selectedModel: ModelDescriptor {
        ModelDescriptor.all.first { $0.id == selectedModelID } ?? ModelDescriptor.all[0]
    }

    private var destinationURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return documents.appendingPathComponent(selectedModel.fileName)
    }

    private var isBusy: Bool {
        switch downloader.state {
        case .downloading, .verifying: return true
        default: return false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    modelPicker
                    modelCard
                    statusCard
                    localModelsCard
                    actionRow
                    storageRow
                    privacyNote
                }
                .padding(16)
            }
            .navigationTitle("模型")
            .navigationBarTitleDisplayMode(.inline)
            .alert("提示", isPresented: $showAlert) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
            .onAppear {
                refreshDiskSpace()
                chatViewModel.refreshLocalModels()
            }
            .onChange(of: scenePhase) { phase in
                if phase == .background {
                    downloader.handleDidEnterBackground()
                } else if phase == .active {
                    refreshDiskSpace()
                }
            }
        }
    }

    private var modelPicker: some View {
        Picker("模型", selection: $selectedModelID) {
            ForEach(ModelDescriptor.all) { model in
                Text(model.displayName).tag(model.id)
            }
        }
        .pickerStyle(.segmented)
        .disabled(isBusy)
    }

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(selectedModel.fileName)
                .font(.subheadline.bold())
                .textSelection(.enabled)
            Text(selectedModel.repoId)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Label(selectedModel.formattedSize, systemImage: "internaldrive")
                Label("GGUF · q4_k_m", systemImage: "shippingbox")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            Text(selectedModel.note)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch downloader.state {
            case .idle:
                Text("尚未下载")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

            case .downloading(let info):
                if info.totalBytes > 0 {
                    ProgressView(value: info.fractionCompleted)
                } else {
                    ProgressView()
                }
                HStack {
                    Text(info.formattedProgressText)
                    Spacer()
                    Text(info.formattedSpeedText)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let remaining = info.estimatedSecondsRemaining, remaining > 0 {
                    Text("预计剩余 \(formattedDuration(remaining))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

            case .paused(let hasResumeData, let writtenBytes):
                Text(
                    hasResumeData
                    ? String(format: "已暂停（已缓存 %.1f MB，可断点续传）", Double(writtenBytes) / 1_048_576)
                    : "已暂停（无续传数据，将继续时重新开始）"
                )
                .font(.subheadline)
                .foregroundStyle(.orange)

            case .verifying:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在校验 GGUF 文件头与完整性…")
                        .font(.subheadline)
                }

            case .completed(let url):
                Text("已就绪：\(url.lastPathComponent)")
                    .font(.subheadline)
                    .foregroundStyle(.green)

            case .failed(let message):
                Text("下载失败：\(message)")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var actionRow: some View {
        HStack(spacing: 12) {
            switch downloader.state {
            case .idle, .failed:
                Button("开始下载") { startDownload(forceRestart: false) }
                    .buttonStyle(.borderedProminent)

            case .downloading:
                Button("暂停") { downloader.pauseDownload() }
                    .buttonStyle(.borderedProminent)
                Button("取消", role: .destructive) { downloader.cancelAndCleanup() }
                    .buttonStyle(.bordered)

            case .paused(let hasResumeData, _):
                Button(hasResumeData ? "继续下载" : "重新下载") { startDownload(forceRestart: !hasResumeData) }
                    .buttonStyle(.borderedProminent)
                Button("取消", role: .destructive) { downloader.cancelAndCleanup() }
                    .buttonStyle(.bordered)

            case .verifying:
                EmptyView()

            case .completed:
                if chatViewModel.isModelLoaded {
                    Button("重新下载") { startDownload(forceRestart: true) }
                        .buttonStyle(.bordered)
                } else {
                    Button("加载到对话") {
                        if let url = downloader.completedModelURL {
                            chatViewModel.loadModelAsync(from: url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("重新下载") { startDownload(forceRestart: true) }
                        .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 列出 Documents 里已有的 .gguf，点一下直接加载（不依赖下载状态）
    private var localModelsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本机模型")
                    .font(.subheadline.bold())
                Spacer()
                Button("刷新") {
                    chatViewModel.refreshLocalModels()
                }
                .font(.caption)
            }

            if chatViewModel.localModels.isEmpty {
                Text("Documents 里还没找到 .gguf 文件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(chatViewModel.localModels, id: \.self) { url in
                    Button {
                        chatViewModel.loadModelAsync(from: url)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(url.lastPathComponent)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(byteText(chatViewModel.fileSize(url)))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if chatViewModel.isModelLoaded,
                               chatViewModel.modelDetailText.contains(url.lastPathComponent) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(chatViewModel.isLoadingModel)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func byteText(_ bytes: Int64) -> String {
        bytes >= 1_073_741_824
            ? String(format: "%.2f GB", Double(bytes) / 1_073_741_824)
            : String(format: "%.0f MB", Double(bytes) / 1_048_576)
    }

    private var storageRow: some View {
        HStack {
            Label("可用空间 \(diskSpaceText)", systemImage: "internaldrive")
            Spacer()
            Button("刷新") { refreshDiskSpace() }
                .font(.caption)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var privacyNote: some View {
        Text("模型直接从 Hugging Face 下载到本机 Documents，不上传任何对话内容。下载中断可从「暂停」处续传。")
            .font(.caption2)
            .foregroundStyle(.tertiary)
    }

    // MARK: 动作

    private func startDownload(forceRestart: Bool) {
        guard let url = selectedModel.resolveURL else {
            return
        }
        let available = HFModelDownloadManager.availableDiskSpace(for: destinationURL.deletingLastPathComponent()) ?? 0
        if available > 0, available < selectedModel.approxBytes + 300_000_000 {
            alertMessage = String(
                format: "空间不足：这个模型约需 %.2f GB，当前可用 %.2f GB。请先清理后再下载。",
                Double(selectedModel.approxBytes) / 1_073_741_824,
                Double(available) / 1_073_741_824
            )
            showAlert = true
            return
        }
        downloader.startDownload(from: url, saveTo: destinationURL, forceRestart: forceRestart)
    }

    private func refreshDiskSpace() {
        let directory = destinationURL.deletingLastPathComponent()
        if let available = HFModelDownloadManager.availableDiskSpace(for: directory) {
            diskSpaceText = String(format: "%.1f GB", Double(available) / 1_073_741_824)
        } else {
            diskSpaceText = "—"
        }
    }

    private func formattedDuration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return String(format: "%.0f 秒", seconds) }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) 分钟" }
        return String(format: "%d 小时 %d 分", minutes / 60, minutes % 60)
    }
}
