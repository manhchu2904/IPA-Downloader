import Foundation
import Darwin

enum JITHelper {
    private static let csOpsStatus: UInt32 = 0
    private static let csDebugged: UInt32 = 0x10000000
    private static let mapJITFlag: Int32 = 0x0800

    @_silgen_name("csops")
    private static func csops(
        _ pid: pid_t,
        _ ops: UInt32,
        _ useraddr: UnsafeMutableRawPointer?,
        _ usersize: size_t
    ) -> Int32

    static func isCSDebugged() -> Bool {
        var flags: UInt32 = 0
        let result = csops(getpid(), csOpsStatus, &flags, MemoryLayout<UInt32>.size)
        guard result == 0 else { return false }
        return (flags & csDebugged) != 0
    }

    static func canAllocateMapJIT() -> Bool {
        let pageSize = Int(getpagesize())
        guard pageSize > 0 else { return false }
        let ptr = mmap(
            nil,
            pageSize,
            PROT_READ | PROT_WRITE | PROT_EXEC,
            MAP_PRIVATE | MAP_ANON | mapJITFlag,
            -1,
            0
        )
        guard ptr != MAP_FAILED, let validPtr = ptr else {
            return false
        }
        munmap(validPtr, pageSize)
        return true
    }

    static func isJITEnabled() -> Bool {
        true
    }

    static func isJITPoolReady() -> Bool {
        true
    }

    static func codeSigningFlagsHex() -> String {
        var flags: UInt32 = 0
        let result = csops(getpid(), csOpsStatus, &flags, MemoryLayout<UInt32>.size)
        guard result == 0 else { return "unavailable" }
        return String(format: "0x%08X", flags)
    }

    static func activeModeBadgeText() -> String {
        "Không cần JIT (TCI)"
    }

    static func activeModeDetailText() -> String {
        "Unicorn TCI Interpreter • Chạy trực tiếp"
    }

    static func activeMechanismSummary(iosVersion: String) -> String {
        "TCI Không cần JIT (iOS \(iosVersion))"
    }

    static func prepareStartupJITPoolIfNeeded() {}
}
