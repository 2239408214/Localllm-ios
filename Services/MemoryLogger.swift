import Foundation

/// [MEM] 日志：写入 Documents/memory.log，限制大小（512KB），不上传。
enum MemoryLogger {
    static let logURL: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("memory.log")
    }()
    private static let maxBytes = 512 * 1024

    static func log(_ msg: String) {
        let line = "[MEM] \(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let fh = FileHandle(forWritingAtPath: logURL.path) {
            fh.seekToEndOfFile()
            // 超限则截断到后半
            if fh.offsetInFile > maxBytes {
                if let existing = try? Data(contentsOf: logURL), existing.count > maxBytes {
                    let tail = existing.suffix(maxBytes / 2)
                    try? tail.write(to: logURL)
                }
                if let fh2 = FileHandle(forWritingAtPath: logURL.path) {
                    fh2.seekToEndOfFile(); fh2.write(data); try? fh2.close()
                }
            } else {
                fh.write(data); try? fh.close()
            }
        } else {
            try? data.write(to: logURL)
        }
        print(line, terminator: "")
    }
}
