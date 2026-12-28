import AppKit
import CoreGraphics
import Darwin

/// 零权限远程桌面输入识别器（仅读取鼠标事件发送方 PID 并缓存进程名，热路径 O(1) 零分配）
/// - 检测到常见远控进程接管鼠标时置 `active = true`，自动交还系统原生光标
/// - 本地物理 HID 鼠标操作且距上次远控事件超过 0.5s 时自动恢复隐藏
struct RemoteInputDetector {
    static let remoteProcessPrefixes: [String] = [
        "uuremote", "sunlogin", "rustdesk", "todesk", "teamviewer", "anydesk",
        "screensharingd", "screensharingagent", "ardagent", "remoting_host",
        "parsecd", "splashtop", "srserver", "jumpdesktopconnect", "oray",
    ]

    private var lastPID: pid_t = -1
    private var lastName = ""
    private var lastPIDIsRemote = false
    private var lastRemoteTime: TimeInterval = -Double.infinity
    private(set) var active = false

    static func isRemoteProcessName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let lower = name.lowercased()
        return remoteProcessPrefixes.contains { lower.hasPrefix($0) }
    }

    static func resolveProcessName(pid: pid_t) -> String {
        guard pid > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: 1024)
        let len = proc_name(pid, &buf, UInt32(buf.count))
        if len > 0 {
            return String(cString: buf)
        }
        return NSRunningApplication(processIdentifier: pid)?.executableURL?.lastPathComponent ?? ""
    }

    mutating func reset() {
        lastPID = -1
        lastName = ""
        lastPIDIsRemote = false
        lastRemoteTime = -Double.infinity
        active = false
    }

    @discardableResult
    mutating func inspect(
        pid: pid_t,
        eventType: NSEvent.EventType,
        hasMoveDelta: Bool,
        hidSecondsSinceMove: Double,
        now: TimeInterval,
        processNameResolver: (pid_t) -> String = RemoteInputDetector.resolveProcessName(pid:)
    ) -> Bool {
        if pid != lastPID {
            lastPID = pid
            lastName = pid > 0 ? processNameResolver(pid) : ""
            lastPIDIsRemote = pid > 0 && Self.isRemoteProcessName(lastName)
        }
        if lastPIDIsRemote {
            active = true
            lastRemoteTime = now
            return true
        }
        if active {
            let isHardwareSource = (pid == 0 || lastName == "WindowServer" || hidSecondsSinceMove < 0.12)
            let isRelevantType = (
                eventType == .mouseMoved
                || eventType == .leftMouseDragged
                || eventType == .rightMouseDragged
                || eventType == .leftMouseDown
                || eventType == .rightMouseDown
                || eventType == .otherMouseDown
                || eventType == .scrollWheel
            )
            let isMeaningfulInput = hasMoveDelta
                || eventType == .leftMouseDown
                || eventType == .rightMouseDown
                || eventType == .otherMouseDown
            if isHardwareSource && isRelevantType && isMeaningfulInput && (now - lastRemoteTime) > 0.5 {
                active = false
            }
        }
        return active
    }

    mutating func inspect(_ event: NSEvent) {
        guard let cg = event.cgEvent else { return }
        let pid = pid_t(truncatingIfNeeded: cg.getIntegerValueField(.eventSourceUnixProcessID))
        // 仅在远控已激活时才查询 HID 硬件空闲秒数，本地常规路径零额外系统调用
        let hidEventType: CGEventType = (event.type == .scrollWheel) ? .scrollWheel : .mouseMoved
        let hidSec: Double = active
            ? CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: hidEventType)
            : .infinity
        let hasDelta = (event.type == .scrollWheel)
            ? (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0)
            : (event.deltaX != 0 || event.deltaY != 0)
        inspect(
            pid: pid,
            eventType: event.type,
            hasMoveDelta: hasDelta,
            hidSecondsSinceMove: hidSec,
            now: ProcessInfo.processInfo.systemUptime
        )
    }

    @discardableResult
    mutating func checkLocalHardwareTakeover(hidSecondsSinceMove: Double, now: TimeInterval) -> Bool {
        if active && hidSecondsSinceMove < 0.12 && (now - lastRemoteTime) > 0.5 {
            active = false
        }
        return active
    }
}
