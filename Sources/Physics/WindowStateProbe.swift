import AppKit
import CoreGraphics
import Foundation

/// 零桥接 WindowServer 探针：检测系统菜单展开与前台全屏应用（校验 CG 屏幕 origin 归属 + layer=24 菜单栏区分普通最大化）
struct WindowProbeResult {
    var menuOpen: Bool
    var fullscreenActive: Bool
}

enum WindowStateProbe {
    static let ignoredFullscreenOwners: Set<String> = [
        "Window Server", "Dock", "Finder", "Wallpaper", "Control Center",
        "WindowManager", "Notification Center",
        "访达", "程序坞", "控制中心", "墙纸", "通知中心"
    ]
    static let ignoredFullscreenBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.wallpaper.agent",
        "com.apple.WindowManager",
        "com.apple.notificationcenterui",
        "com.apple.loginwindow",
        "com.apple.ScreenSaver.Engine"
    ]
    static let notchHeightTolerance: CGFloat = 44.0

    private static let keyLayer = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
    private static let keyOwnerPID = Unmanaged.passUnretained(kCGWindowOwnerPID).toOpaque()
    private static let keyAlpha = Unmanaged.passUnretained(kCGWindowAlpha).toOpaque()
    private static let keyOwnerName = Unmanaged.passUnretained(kCGWindowOwnerName).toOpaque()
    private static let keyBounds = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()

    private struct RawWindowInfo {
        var layer: Int32
        var pid: pid_t = 0
        var alpha: Double = 1.0
        var ownerName: String?
        var rect: CGRect?
    }

    private static func readRawWindow(_ dict: CFDictionary, readFullscreenFields: Bool) -> RawWindowInfo {
        var layerNum: Int32 = -1
        if let lPtr = CFDictionaryGetValue(dict, keyLayer) {
            let num = Unmanaged<CFNumber>.fromOpaque(lPtr).takeUnretainedValue()
            CFNumberGetValue(num, .sInt32Type, &layerNum)
        }
        var info = RawWindowInfo(layer: layerNum)
        guard readFullscreenFields else { return info }

        if layerNum == 24 {
            if let aPtr = CFDictionaryGetValue(dict, keyAlpha) {
                let num = Unmanaged<CFNumber>.fromOpaque(aPtr).takeUnretainedValue()
                CFNumberGetValue(num, .doubleType, &info.alpha)
            }
            if info.alpha > 0.5, let bPtr = CFDictionaryGetValue(dict, keyBounds) {
                let bDict = Unmanaged<CFDictionary>.fromOpaque(bPtr).takeUnretainedValue()
                info.rect = CGRect(dictionaryRepresentation: bDict)
            }
            return info
        }

        guard layerNum == 0 else { return info }
        if let pPtr = CFDictionaryGetValue(dict, keyOwnerPID) {
            let num = Unmanaged<CFNumber>.fromOpaque(pPtr).takeUnretainedValue()
            CFNumberGetValue(num, .sInt32Type, &info.pid)
        }
        if let aPtr = CFDictionaryGetValue(dict, keyAlpha) {
            let num = Unmanaged<CFNumber>.fromOpaque(aPtr).takeUnretainedValue()
            CFNumberGetValue(num, .doubleType, &info.alpha)
        }
        if let nPtr = CFDictionaryGetValue(dict, keyOwnerName) {
            info.ownerName = Unmanaged<CFString>.fromOpaque(nPtr).takeUnretainedValue() as String
        }
        if let bPtr = CFDictionaryGetValue(dict, keyBounds) {
            let bDict = Unmanaged<CFDictionary>.fromOpaque(bPtr).takeUnretainedValue()
            info.rect = CGRect(dictionaryRepresentation: bDict)
        }
        return info
    }

    static func isIgnoredFullscreenOwner(
        ownerName: String?,
        pid: pid_t,
        bundleIDResolver: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
    ) -> Bool {
        if let ownerName, ignoredFullscreenOwners.contains(ownerName) {
            return true
        }
        if pid > 0, let bundleID = bundleIDResolver(pid), ignoredFullscreenBundleIDs.contains(bundleID) {
            return true
        }
        return false
    }

    /// Cocoa 全局坐标（左下原点 Y↑）转换为 CoreGraphics 窗口坐标（主屏左上原点 Y↓）
    static func toCGScreenFrames(_ cocoaFrames: [CGRect]) -> [CGRect] {
        guard !cocoaFrames.isEmpty else { return [] }
        let primaryH = cocoaFrames.first(where: { $0.origin == .zero })?.height ?? cocoaFrames[0].height
        return cocoaFrames.map { f in
            CGRect(x: f.minX, y: primaryH - f.maxY, width: f.width, height: f.height)
        }
    }

    /// 精确判定窗口矩形是否归属某屏幕且为真全屏（排除异构大屏撞尺与同屏存在常驻菜单栏的普通最大化窗口）
    static func isFullscreenRect(_ rect: CGRect, matching screenFramesCG: [CGRect], hasVisibleMenubar: [Bool]) -> Bool {
        guard !screenFramesCG.isEmpty else { return false }
        for (idx, scr) in screenFramesCG.enumerated() {
            guard abs(rect.minX - scr.minX) <= 2.0, abs(rect.width - scr.width) <= 2.0 else {
                continue
            }
            // 情况 A：完全覆盖整块屏幕
            if abs(rect.minY - scr.minY) <= 2.0 && abs(rect.height - scr.height) <= 2.0 {
                return true
            }
            // 情况 B：刘海屏原生全屏（顶部让出刘海安全区，底部贴齐屏底，且同屏无常驻可见菜单栏）
            let topGap = rect.minY - scr.minY
            let menubarVisible = idx < hasVisibleMenubar.count ? hasVisibleMenubar[idx] : false
            if topGap > 2.0 && topGap <= notchHeightTolerance && abs(rect.maxY - scr.maxY) <= 2.0 && !menubarVisible {
                return true
            }
        }
        return false
    }

    /// 解析单个窗口 CFDictionary（严格使用 Int32 + `.sInt32Type` 读取 C int 类型的 `kCGWindowLayer`）
    static func parseWindowDict(
        _ dict: CFDictionary,
        myPID: pid_t,
        screenFramesCG: [CGRect],
        hasVisibleMenubar: [Bool],
        checkFullscreen: Bool,
        bundleIDResolver: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
    ) -> (isMenu: Bool, isFullscreen: Bool) {
        let info = readRawWindow(dict, readFullscreenFields: checkFullscreen && !screenFramesCG.isEmpty)
        if info.layer == 101 {
            return (true, false)
        }
        guard checkFullscreen && info.layer == 0 && !screenFramesCG.isEmpty else {
            return (false, false)
        }
        if info.pid == myPID || info.alpha <= 0.9 {
            return (false, false)
        }
        guard let rect = info.rect,
              isFullscreenRect(rect, matching: screenFramesCG, hasVisibleMenubar: hasVisibleMenubar) else {
            return (false, false)
        }
        if isIgnoredFullscreenOwner(ownerName: info.ownerName, pid: info.pid, bundleIDResolver: bundleIDResolver) {
            return (false, false)
        }
        return (false, true)
    }

    static func probe(myPID: pid_t, screenFramesCG: [CGRect], checkFullscreen: Bool) -> WindowProbeResult {
        var isMenu = false
        var isFullscreen = false
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) else {
            return WindowProbeResult(menuOpen: false, fullscreenActive: false)
        }
        let count = CFArrayGetCount(rawList)
        let shouldScanFullscreen = checkFullscreen && !screenFramesCG.isEmpty

        var hasVisibleMenubar = [Bool](repeating: false, count: screenFramesCG.count)
        var candidates: [(rect: CGRect, pid: pid_t, ownerName: String?)] = []
        var minScrW: CGFloat = .greatestFiniteMagnitude
        var minScrH: CGFloat = .greatestFiniteMagnitude
        if shouldScanFullscreen {
            candidates.reserveCapacity(8)
            for scr in screenFramesCG {
                if scr.width < minScrW { minScrW = scr.width }
                if scr.height < minScrH { minScrH = scr.height }
            }
            minScrH = max(0, minScrH - notchHeightTolerance)
        }

        for idx in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(rawList, idx) else { continue }
            let dict = Unmanaged<CFDictionary>.fromOpaque(ptr).takeUnretainedValue()
            let info = readRawWindow(dict, readFullscreenFields: shouldScanFullscreen)
            if info.layer == 101 {
                isMenu = true
                if !shouldScanFullscreen { break }
                continue
            }
            guard shouldScanFullscreen else { continue }

            if info.layer == 24 {
                if let rect = info.rect, rect.height >= 18.0 && rect.height <= 50.0 {
                    for (si, scr) in screenFramesCG.enumerated() {
                        if abs(rect.minX - scr.minX) <= 2.0 && abs(rect.width - scr.width) <= 2.0 && abs(rect.minY - scr.minY) <= 2.0 {
                            hasVisibleMenubar[si] = true
                        }
                    }
                }
                continue
            }

            guard info.layer == 0, info.pid != myPID, info.alpha > 0.9, let rect = info.rect else { continue }
            guard rect.width >= minScrW - 2.0 && rect.height >= minScrH - 2.0 else { continue }
            if let owner = info.ownerName, ignoredFullscreenOwners.contains(owner) { continue }
            candidates.append((rect: rect, pid: info.pid, ownerName: info.ownerName))
        }

        if shouldScanFullscreen {
            for cand in candidates {
                guard isFullscreenRect(cand.rect, matching: screenFramesCG, hasVisibleMenubar: hasVisibleMenubar) else {
                    continue
                }
                if !isIgnoredFullscreenOwner(ownerName: cand.ownerName, pid: cand.pid) {
                    isFullscreen = true
                    break
                }
            }
        }
        return WindowProbeResult(menuOpen: isMenu, fullscreenActive: isFullscreen)
    }
}
