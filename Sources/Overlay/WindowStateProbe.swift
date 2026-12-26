import CoreGraphics
import Foundation

/// 零桥接 WindowServer 探针：检测系统菜单展开与前台全屏应用（修复 32/64 位宽度错配，兼容刘海屏 <= 44pt）
struct WindowProbeResult {
    var menuOpen: Bool
    var fullscreenActive: Bool
}

enum WindowStateProbe {
    static let ignoredFullscreenOwners: Set<String> = [
        "Window Server", "Dock", "Finder", "Wallpaper", "Control Center"
    ]
    static let notchHeightTolerance: CGFloat = 44.0

    static func isFullscreenRect(_ rect: CGRect, matching screenSizes: [CGSize]) -> Bool {
        guard !screenSizes.isEmpty else { return false }
        return screenSizes.contains { sz in
            let wMatch = abs(rect.width - sz.width) <= 2.0
            let hDiff = sz.height - rect.height
            let hMatch = (hDiff >= -2.0 && hDiff <= notchHeightTolerance)
            return wMatch && hMatch
        }
    }

    /// 解析单个窗口 CFDictionary（严格使用 Int32 + `.sInt32Type` 读取 C int 类型的 `kCGWindowLayer`）
    static func parseWindowDict(
        _ dict: CFDictionary,
        myPID: pid_t,
        screenSizes: [CGSize],
        checkFullscreen: Bool
    ) -> (isMenu: Bool, isFullscreen: Bool) {
        let keyLayer = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
        let keyOwnerPID = Unmanaged.passUnretained(kCGWindowOwnerPID).toOpaque()
        let keyAlpha = Unmanaged.passUnretained(kCGWindowAlpha).toOpaque()
        let keyOwnerName = Unmanaged.passUnretained(kCGWindowOwnerName).toOpaque()
        let keyBounds = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()

        // 修复 P0：64 位 macOS 上必须用 Int32 + .sInt32Type，否则高 32 位残留 0xFFFFFFFF 导致恒假
        var layerNum: Int32 = -1
        if let lPtr = CFDictionaryGetValue(dict, keyLayer) {
            let num = Unmanaged<CFNumber>.fromOpaque(lPtr).takeUnretainedValue()
            CFNumberGetValue(num, .sInt32Type, &layerNum)
        }
        if layerNum == 101 {
            return (true, false)
        }
        guard checkFullscreen && layerNum == 0 && !screenSizes.isEmpty else {
            return (false, false)
        }
        if let pPtr = CFDictionaryGetValue(dict, keyOwnerPID) {
            var pid: pid_t = 0
            let num = Unmanaged<CFNumber>.fromOpaque(pPtr).takeUnretainedValue()
            CFNumberGetValue(num, .sInt32Type, &pid)
            if pid == myPID { return (false, false) }
        }
        if let aPtr = CFDictionaryGetValue(dict, keyAlpha) {
            var alpha: Double = 1.0
            let num = Unmanaged<CFNumber>.fromOpaque(aPtr).takeUnretainedValue()
            CFNumberGetValue(num, .doubleType, &alpha)
            if alpha <= 0.9 { return (false, false) }
        }
        if let nPtr = CFDictionaryGetValue(dict, keyOwnerName) {
            let owner = Unmanaged<CFString>.fromOpaque(nPtr).takeUnretainedValue() as String
            if ignoredFullscreenOwners.contains(owner) { return (false, false) }
        }
        if let bPtr = CFDictionaryGetValue(dict, keyBounds) {
            let bDict = Unmanaged<CFDictionary>.fromOpaque(bPtr).takeUnretainedValue()
            if let rect = CGRect(dictionaryRepresentation: bDict),
               isFullscreenRect(rect, matching: screenSizes) {
                return (false, true)
            }
        }
        return (false, false)
    }

    static func probe(myPID: pid_t, screenSizes: [CGSize], checkFullscreen: Bool) -> WindowProbeResult {
        var isMenu = false
        var isFullscreen = false
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) else {
            return WindowProbeResult(menuOpen: false, fullscreenActive: false)
        }
        let count = CFArrayGetCount(rawList)
        for idx in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(rawList, idx) else { continue }
            let dict = Unmanaged<CFDictionary>.fromOpaque(ptr).takeUnretainedValue()
            let r = parseWindowDict(dict, myPID: myPID, screenSizes: screenSizes, checkFullscreen: checkFullscreen && !isFullscreen)
            if r.isMenu {
                isMenu = true
                if !checkFullscreen { break }
            }
            if r.isFullscreen {
                isFullscreen = true
            }
        }
        return WindowProbeResult(menuOpen: isMenu, fullscreenActive: isFullscreen)
    }
}
