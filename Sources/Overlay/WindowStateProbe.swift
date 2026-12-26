import CoreGraphics
import Foundation

/// 零桥接 WindowServer 探针：检测系统菜单展开与前台全屏应用（兼容刘海屏 <= 44pt 高度差）
struct WindowProbeResult {
    var menuOpen: Bool
    var fullscreenActive: Bool
}

enum WindowStateProbe {
    static let ignoredFullscreenOwners: Set<String> = [
        "Window Server", "Dock", "Finder", "Wallpaper", "Control Center"
    ]
    /// 刘海屏全屏菜单栏避让高度容差（macOS 常见刘海区 32~38pt，放宽至 44pt）
    static let notchHeightTolerance: CGFloat = 44.0

    /// 判断窗口矩形是否构成某块屏幕上的全屏应用（宽偏差 <= 2pt，高差 0~44pt）
    static func isFullscreenRect(_ rect: CGRect, matching screenSizes: [CGSize]) -> Bool {
        guard !screenSizes.isEmpty else { return false }
        return screenSizes.contains { sz in
            let wMatch = abs(rect.width - sz.width) <= 2.0
            let hDiff = sz.height - rect.height
            let hMatch = (hDiff >= -2.0 && hDiff <= notchHeightTolerance)
            return wMatch && hMatch
        }
    }

    /// 执行一次零桥接 `CFArray` 窗口遍历（必须在后台 utility 队列调用）
    static func probe(myPID: pid_t, screenSizes: [CGSize], checkFullscreen: Bool) -> WindowProbeResult {
        var isMenu = false
        var isFullscreen = false
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) else {
            return WindowProbeResult(menuOpen: false, fullscreenActive: false)
        }
        let count = CFArrayGetCount(rawList)
        let keyLayer = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
        let keyOwnerPID = Unmanaged.passUnretained(kCGWindowOwnerPID).toOpaque()
        let keyAlpha = Unmanaged.passUnretained(kCGWindowAlpha).toOpaque()
        let keyOwnerName = Unmanaged.passUnretained(kCGWindowOwnerName).toOpaque()
        let keyBounds = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()

        for idx in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(rawList, idx) else { continue }
            let dict = unsafeBitCast(ptr, to: CFDictionary.self)
            var layerNum: Int = -1
            if let lPtr = CFDictionaryGetValue(dict, keyLayer) {
                CFNumberGetValue(unsafeBitCast(lPtr, to: CFNumber.self), .intType, &layerNum)
            }
            if layerNum == 101 {
                isMenu = true
                if !checkFullscreen { break }
                continue
            }
            if checkFullscreen && !isFullscreen && layerNum == 0 && !screenSizes.isEmpty {
                if let pPtr = CFDictionaryGetValue(dict, keyOwnerPID) {
                    var pid: pid_t = 0
                    CFNumberGetValue(unsafeBitCast(pPtr, to: CFNumber.self), .sInt32Type, &pid)
                    if pid == myPID { continue }
                }
                if let aPtr = CFDictionaryGetValue(dict, keyAlpha) {
                    var alpha: Double = 1.0
                    CFNumberGetValue(unsafeBitCast(aPtr, to: CFNumber.self), .doubleType, &alpha)
                    if alpha <= 0.9 { continue }
                }
                if let nPtr = CFDictionaryGetValue(dict, keyOwnerName) {
                    let owner = unsafeBitCast(nPtr, to: CFString.self) as String
                    if ignoredFullscreenOwners.contains(owner) { continue }
                }
                if let bPtr = CFDictionaryGetValue(dict, keyBounds) {
                    let bDict = unsafeBitCast(bPtr, to: CFDictionary.self)
                    if let rect = CGRect(dictionaryRepresentation: bDict),
                       isFullscreenRect(rect, matching: screenSizes) {
                        isFullscreen = true
                    }
                }
            }
        }
        return WindowProbeResult(menuOpen: isMenu, fullscreenActive: isFullscreen)
    }
}
