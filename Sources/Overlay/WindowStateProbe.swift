import CoreGraphics
import Foundation

/// 零桥接 WindowServer 探针：检测系统菜单展开与前台全屏应用（校验 CG 屏幕 origin 归属 + layer=24 菜单栏区分普通最大化）
struct WindowProbeResult {
    var menuOpen: Bool
    var fullscreenActive: Bool
}

enum WindowStateProbe {
    static let ignoredFullscreenOwners: Set<String> = [
        "Window Server", "Dock", "Finder", "Wallpaper", "Control Center"
    ]
    static let notchHeightTolerance: CGFloat = 44.0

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
        checkFullscreen: Bool
    ) -> (isMenu: Bool, isFullscreen: Bool) {
        let keyLayer = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
        let keyOwnerPID = Unmanaged.passUnretained(kCGWindowOwnerPID).toOpaque()
        let keyAlpha = Unmanaged.passUnretained(kCGWindowAlpha).toOpaque()
        let keyOwnerName = Unmanaged.passUnretained(kCGWindowOwnerName).toOpaque()
        let keyBounds = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()

        var layerNum: Int32 = -1
        if let lPtr = CFDictionaryGetValue(dict, keyLayer) {
            let num = Unmanaged<CFNumber>.fromOpaque(lPtr).takeUnretainedValue()
            CFNumberGetValue(num, .sInt32Type, &layerNum)
        }
        if layerNum == 101 {
            return (true, false)
        }
        guard checkFullscreen && layerNum == 0 && !screenFramesCG.isEmpty else {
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
               isFullscreenRect(rect, matching: screenFramesCG, hasVisibleMenubar: hasVisibleMenubar) {
                return (false, true)
            }
        }
        return (false, false)
    }

    static func probe(myPID: pid_t, screenFramesCG: [CGRect], checkFullscreen: Bool) -> WindowProbeResult {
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

        var hasVisibleMenubar = [Bool](repeating: false, count: screenFramesCG.count)
        var candidates: [CGRect] = []
        if checkFullscreen {
            candidates.reserveCapacity(8)
        }

        for idx in 0..<count {
            guard let ptr = CFArrayGetValueAtIndex(rawList, idx) else { continue }
            let dict = Unmanaged<CFDictionary>.fromOpaque(ptr).takeUnretainedValue()
            var layerNum: Int32 = -1
            if let lPtr = CFDictionaryGetValue(dict, keyLayer) {
                let num = Unmanaged<CFNumber>.fromOpaque(lPtr).takeUnretainedValue()
                CFNumberGetValue(num, .sInt32Type, &layerNum)
            }
            if layerNum == 101 {
                isMenu = true
                if !checkFullscreen { break }
                continue
            }
            guard checkFullscreen, !screenFramesCG.isEmpty else { continue }

            if layerNum == 24 {
                var alpha: Double = 1.0
                if let aPtr = CFDictionaryGetValue(dict, keyAlpha) {
                    let num = Unmanaged<CFNumber>.fromOpaque(aPtr).takeUnretainedValue()
                    CFNumberGetValue(num, .doubleType, &alpha)
                }
                guard alpha > 0.5,
                      let bPtr = CFDictionaryGetValue(dict, keyBounds) else { continue }
                let bDict = Unmanaged<CFDictionary>.fromOpaque(bPtr).takeUnretainedValue()
                if let rect = CGRect(dictionaryRepresentation: bDict),
                   rect.height >= 18.0 && rect.height <= 50.0 {
                    for (si, scr) in screenFramesCG.enumerated() {
                        if abs(rect.minX - scr.minX) <= 2.0 && abs(rect.width - scr.width) <= 2.0 && abs(rect.minY - scr.minY) <= 2.0 {
                            hasVisibleMenubar[si] = true
                        }
                    }
                }
                continue
            }

            guard layerNum == 0 else { continue }
            if let pPtr = CFDictionaryGetValue(dict, keyOwnerPID) {
                var pid: pid_t = 0
                let num = Unmanaged<CFNumber>.fromOpaque(pPtr).takeUnretainedValue()
                CFNumberGetValue(num, .sInt32Type, &pid)
                if pid == myPID { continue }
            }
            if let aPtr = CFDictionaryGetValue(dict, keyAlpha) {
                var alpha: Double = 1.0
                let num = Unmanaged<CFNumber>.fromOpaque(aPtr).takeUnretainedValue()
                CFNumberGetValue(num, .doubleType, &alpha)
                if alpha <= 0.9 { continue }
            }
            if let nPtr = CFDictionaryGetValue(dict, keyOwnerName) {
                let owner = Unmanaged<CFString>.fromOpaque(nPtr).takeUnretainedValue() as String
                if ignoredFullscreenOwners.contains(owner) { continue }
            }
            if let bPtr = CFDictionaryGetValue(dict, keyBounds) {
                let bDict = Unmanaged<CFDictionary>.fromOpaque(bPtr).takeUnretainedValue()
                if let rect = CGRect(dictionaryRepresentation: bDict) {
                    candidates.append(rect)
                }
            }
        }

        if checkFullscreen {
            for rect in candidates {
                if isFullscreenRect(rect, matching: screenFramesCG, hasVisibleMenubar: hasVisibleMenubar) {
                    isFullscreen = true
                    break
                }
            }
        }
        return WindowProbeResult(menuOpen: isMenu, fullscreenActive: isFullscreen)
    }
}
