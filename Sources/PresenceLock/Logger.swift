import Foundation

/// Lightweight thread-safe file logger with automatic size rotation.
final class Logger {
    static let shared = Logger()

    private let logURL: URL
    private let formatter: DateFormatter
    private let lock = NSLock()
    private let maxLogBytes: UInt64 = 2 * 1024 * 1024 // 2 MB

    var onNewLine: ((String) -> Void)?

    var logFilePath: String { logURL.path }

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/PresenceLock", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.logURL = dir.appendingPathComponent("presence-lock.log")
        self.formatter = DateFormatter()
        self.formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    }

    func log(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)"
        lock.lock()
        fputs(line + "\n", stdout)
        fflush(stdout)
        rotateIfNeededLocked()
        if let data = (line + "\n").data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logURL.path) {
                if let handle = try? FileHandle(forWritingTo: logURL) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    try? handle.close()
                }
            } else {
                try? data.write(to: logURL)
            }
        }
        let callback = onNewLine
        lock.unlock()

        if let callback {
            DispatchQueue.main.async { callback(line) }
        }
    }

    private func rotateIfNeededLocked() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let size = attrs[.size] as? UInt64,
              size >= maxLogBytes else {
            return
        }
        let backupURL = logURL.deletingPathExtension().appendingPathExtension("prev.log")
        try? FileManager.default.removeItem(at: backupURL)
        try? FileManager.default.moveItem(at: logURL, to: backupURL)
    }
}
