import Foundation

enum Log {
    private static let url = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/TWSBatteryBar.log")

    private static let backupURL = FileManager.default
        .homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/TWSBatteryBar.log.old")

    /// Rotate once the active log reaches 2 MB so BLE scan traffic cannot grow
    /// the file without bound.
    private static let maxBytes: UInt64 = 2 * 1024 * 1024

    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func event(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        print("TWSBatteryBar: \(message)")
        let data = line.data(using: .utf8)!
        rotateIfNeeded()
        if let handle = FileHandle(forWritingAtPath: url.path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    private static func rotateIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? UInt64,
              size >= maxBytes
        else { return }
        try? FileManager.default.removeItem(at: backupURL)
        try? FileManager.default.moveItem(at: url, to: backupURL)
    }
}
