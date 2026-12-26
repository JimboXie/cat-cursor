import AppKit
import CoreGraphics

/// 多显示器缓存与按需懒创建 CatPanel 管理器
/// - 不预热非活跃副屏面板；10s 后或暂停/全屏/锁屏时彻底销毁闲置面板，真正释放已呈递 IOSurface
/// - `syncPanels(targetSize:isPaused:)` 同步刷新活跃屏元数据，暂停态绝不唤醒面板或分配显存
final class ScreenPanelManager {
    struct CachedScreen {
        weak var screen: NSScreen?
        let id: CGDirectDisplayID
        let frame: CGRect
        let visibleFrame: CGRect
        let scale: CGFloat
        let maxHz: Float
    }

    private let defaultSize: CGSize
    private(set) var cachedScreens: [CachedScreen] = []
    private(set) var cachedVisibleFrames: [CGRect] = []
    private(set) var cachedScreenBounds: [(frame: CGRect, visibleFrame: CGRect)] = []
    private(set) var otherScreensByDisplay: [CGDirectDisplayID: [(frame: CGRect, scale: CGFloat)]] = [:]
    private(set) var panelsByDisplay: [CGDirectDisplayID: CatPanel] = [:]
    private(set) var fallbackPanel: CatPanel?
    private(set) var activeDisplayID: CGDirectDisplayID = 0
    private(set) var activeScreenInfo: CachedScreen?
    private var cachedMainDisplayID: CGDirectDisplayID = 0

    private var inactiveReleaseWork: DispatchWorkItem?

    init(defaultSize: CGSize) {
        self.defaultSize = defaultSize
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static func buildCachedScreens() -> [CachedScreen] {
        NSScreen.screens.map { scr in
            CachedScreen(
                screen: scr,
                id: displayID(of: scr),
                frame: scr.frame,
                visibleFrame: scr.visibleFrame,
                scale: scr.backingScaleFactor,
                maxHz: Float(scr.maximumFramesPerSecond)
            )
        }
    }

    var activePanel: CatPanel {
        activePanel(targetSize: defaultSize)
    }

    func activePanel(targetSize: CGSize) -> CatPanel {
        if let p = panelsByDisplay[activeDisplayID] {
            return p
        }
        return getOrCreateFallbackPanel(size: targetSize)
    }

    private func getOrCreateFallbackPanel(size: CGSize) -> CatPanel {
        if let fb = fallbackPanel { return fb }
        let p = CatPanel(size: size, initialScale: activeScreenInfo?.scale)
        fallbackPanel = p
        return p
    }

    private static func destroyPanel(_ panel: CatPanel) {
        panel.setRenderable(false)
        panel.alphaValue = 0
        panel.orderOut(nil)
        panel.metalView.releaseDrawableMemory()
        panel.contentView = nil
    }

    static func resolveScreen(
        containing point: CGPoint,
        cachedScreens: [CachedScreen],
        currentActive: CachedScreen?,
        mainDisplayID: CGDirectDisplayID
    ) -> CachedScreen? {
        if let hit = cachedScreens.first(where: { $0.frame.contains(point) }) {
            return hit
        }
        if let active = currentActive,
           let stillAlive = cachedScreens.first(where: { $0.id == active.id }) {
            return stillAlive
        }
        if let mainHit = cachedScreens.first(where: { $0.id == mainDisplayID }) {
            return mainHit
        }
        return cachedScreens.first
    }

    func screenContaining(_ point: CGPoint) -> CachedScreen? {
        if let active = activeScreenInfo, active.frame.contains(point) {
            return active
        }
        if cachedScreens.isEmpty {
            cachedScreens = Self.buildCachedScreens()
            cachedVisibleFrames = cachedScreens.map(\.visibleFrame)
            cachedScreenBounds = cachedScreens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
            cachedMainDisplayID = NSScreen.main.map(Self.displayID(of:)) ?? 0
        }
        return Self.resolveScreen(
            containing: point,
            cachedScreens: cachedScreens,
            currentActive: activeScreenInfo,
            mainDisplayID: cachedMainDisplayID
        )
    }

    func setActiveScreen(_ info: CachedScreen?) {
        activeScreenInfo = info
        activeDisplayID = info?.id ?? 0
    }

    /// 刷新屏幕几何缓存并清理已拔屏面板；不预热副屏，`isPaused=true` 时绝不调整/显示面板
    func syncPanels(targetSize: CGSize, isPaused: Bool) {
        cachedScreens = Self.buildCachedScreens()
        cachedVisibleFrames = cachedScreens.map(\.visibleFrame)
        cachedScreenBounds = cachedScreens.map { (frame: $0.frame, visibleFrame: $0.visibleFrame) }
        cachedMainDisplayID = NSScreen.main.map(Self.displayID(of:)) ?? 0
        var aliveIDs = Set<CGDirectDisplayID>()
        var nextOthers: [CGDirectDisplayID: [(frame: CGRect, scale: CGFloat)]] = [:]
        for info in cachedScreens {
            aliveIDs.insert(info.id)
            nextOthers[info.id] = cachedScreens.filter { $0.id != info.id }.map { (frame: $0.frame, scale: $0.scale) }
        }
        otherScreensByDisplay = nextOthers

        // 彻底销毁已拔除显示器对应的面板
        for id in Array(panelsByDisplay.keys) where !aliveIDs.contains(id) {
            if let old = panelsByDisplay.removeValue(forKey: id) {
                Self.destroyPanel(old)
            }
        }

        // 若活跃屏仍在线，原地刷新为最新元数据（修复改分辨率/DPI/刷新率后元数据陈旧）
        if let active = activeScreenInfo {
            if let refreshed = cachedScreens.first(where: { $0.id == active.id }) {
                activeScreenInfo = refreshed
            } else {
                activeScreenInfo = nil
                activeDisplayID = 0
            }
        }

        if isPaused { return }

        // 活跃态下仅同步已存在的面板尺寸（不预热副屏）
        for info in cachedScreens {
            guard let existing = panelsByDisplay[info.id] else { continue }
            if info.id == activeDisplayID {
                existing.applyContentSize(targetSize)
                existing.metalView.syncBackingScale(explicitScale: info.scale)
                existing.setRenderable(true)
                if !existing.isVisible {
                    existing.alphaValue = 0
                    existing.orderFrontRegardless()
                }
            }
        }

        if !panelsByDisplay.isEmpty, let fb = fallbackPanel {
            Self.destroyPanel(fb)
            fallbackPanel = nil
        }
    }

    func hideInactivePanels() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, p) in panelsByDisplay where id != activeDisplayID {
            p.setRenderable(false)
            if p.alphaValue != 0 { p.alphaValue = 0 }
        }
        if let active = panelsByDisplay[activeDisplayID] {
            active.setRenderable(true)
        }
        if panelsByDisplay[activeDisplayID] != nil, let fb = fallbackPanel {
            Self.destroyPanel(fb)
            fallbackPanel = nil
        }
        CATransaction.commit()
    }

    func refreshScale(targetSize: CGSize) {
        for info in cachedScreens {
            guard let p = panelsByDisplay[info.id] else { continue }
            guard info.id == activeDisplayID || (p.isVisible && p.alphaValue > 0) else {
                p.applyContentSize(targetSize)
                continue
            }
            p.applyContentSize(targetSize)
            p.metalView.syncBackingScale(explicitScale: info.scale)
        }
        if let fb = fallbackPanel, fb.isVisible {
            fb.applyContentSize(targetSize)
            fb.metalView.syncBackingScale(explicitScale: activeScreenInfo?.scale ?? 2.0)
        }
    }

    /// 彻底销毁全部面板释放 CAMetalLayer 已呈递 IOSurface（暂停/锁屏/全屏立省 2.5~6.5 MB）
    func releasePausedResources(destroyPanels: Bool, clearScreenCache: Bool = false) {
        cancelInactiveRelease()
        if destroyPanels {
            for p in panelsByDisplay.values {
                Self.destroyPanel(p)
            }
            panelsByDisplay.removeAll(keepingCapacity: false)
            if let fb = fallbackPanel {
                Self.destroyPanel(fb)
                fallbackPanel = nil
            }
        } else {
            for p in panelsByDisplay.values {
                p.setRenderable(false)
                p.alphaValue = 0
                p.metalView.releaseDrawableMemory()
            }
            if let fb = fallbackPanel {
                fb.setRenderable(false)
                fb.alphaValue = 0
                fb.metalView.releaseDrawableMemory()
            }
        }
        if clearScreenCache {
            cachedScreens.removeAll(keepingCapacity: false)
            cachedVisibleFrames.removeAll(keepingCapacity: false)
            cachedScreenBounds.removeAll(keepingCapacity: false)
            otherScreensByDisplay.removeAll(keepingCapacity: false)
            activeScreenInfo = nil
            activeDisplayID = 0
        }
    }

    func cancelInactiveRelease() {
        inactiveReleaseWork?.cancel()
        inactiveReleaseWork = nil
    }

    /// 10s 内切屏往返仍热复用；超过 10s 后彻底销毁非活跃副屏 CatPanel 释放 IOSurface
    func scheduleInactiveRelease(isActive: @escaping () -> Bool) {
        cancelInactiveRelease()
        let work = DispatchWorkItem { [weak self] in
            guard let self, isActive() else { return }
            for id in Array(self.panelsByDisplay.keys) where id != self.activeDisplayID {
                if let p = self.panelsByDisplay[id], p.alphaValue == 0 {
                    Self.destroyPanel(p)
                    self.panelsByDisplay.removeValue(forKey: id)
                }
            }
            if self.panelsByDisplay[self.activeDisplayID] != nil, let fb = self.fallbackPanel {
                Self.destroyPanel(fb)
                self.fallbackPanel = nil
            }
        }
        inactiveReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: work)
    }

    /// 切换/恢复活跃屏时按需懒创建目标屏 CatPanel
    func activatePanel(for info: CachedScreen, targetSize: CGSize) -> CatPanel {
        setActiveScreen(info)
        let panel: CatPanel
        if let existing = panelsByDisplay[info.id] {
            panel = existing
            panel.applyContentSize(targetSize)
            panel.metalView.syncBackingScale(explicitScale: info.scale)
        } else {
            let p = CatPanel(size: targetSize, initialScale: info.scale)
            p.alphaValue = 0
            panelsByDisplay[info.id] = p
            panel = p
            if let fb = fallbackPanel {
                Self.destroyPanel(fb)
                fallbackPanel = nil
            }
        }
        panel.setRenderable(true)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        return panel
    }
}
