import Foundation
import Darwin

enum DebugLogger {
    private static let lock = NSLock()
    private static let maxLogBytes = 512 * 1024
    private static let isoFormatter = ISO8601DateFormatter()

    static var logURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("debug.log")
    }

    static func start() {
        trimIfOversized()
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        freopen(logURL.path, "a+", stderr)
        setvbuf(stderr, nil, _IONBF, 0)
        log("IPA Downloader launch (JIT=\(JITHelper.isJITEnabled()), flags=\(JITHelper.codeSigningFlagsHex()))")
    }

    static func log(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let ts = isoFormatter.string(from: Date())
        fputs("[\(ts)] \(message)\n", stderr)
    }

    static func readLog() -> String {
        (try? String(contentsOf: logURL, encoding: .utf8)) ?? "(Chưa có log)"
    }

    static func clearLog() {
        lock.lock()
        defer { lock.unlock() }
        try? "".write(to: logURL, atomically: true, encoding: .utf8)
        let ts = isoFormatter.string(from: Date())
        fputs("[\(ts)] Log cleared\n", stderr)
    }

    private static func trimIfOversized() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let size = attrs[.size] as? Int,
              size > maxLogBytes else {
            return
        }
        try? "".write(to: logURL, atomically: true, encoding: .utf8)
    }
}
