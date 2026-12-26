import AppKit
import CoreGraphics

/// 多显示器缓存与按屏 CatPanel 槽位管理器（防拔屏幽灵引用、副屏 10s orderOut+回收显存、自动清理 fallbackPanel）
final class ScreenPanelManager {
    struct CachedScreen {
        let screen: NSScreen?
        let id: CGDirectDisplayID
        let frame: CGRect
        let visibleFrame: CGRect
        let scale: CGFloat
        let maxHz: Float
    }

    private(set) var cachedScreens: [CachedScreen] = []
    private(set) var cachedVisibleFrames: [CGRect] = []
    private(set) var otherScreensByDisplay: [CGDirectDisplayID: [(frame: CGRect, scale: CGFloat)]] = [:]
    private(set) var panelsByDisplay: [CGDirectDisplayID: CatPanel] = [:]
    private(set) var fallbackPanel: CatPanel?
    private(set) var activeDisplayID: CGDirectDisplayID = 0
    private(set) var activeScreenInfo: CachedScreen?
    private var cachedMainDisplayID: CGDirectDisplayID = 0

    private var inactiveReleaseWork: DispatchWorkItem?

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
        if let p = panelsByDisplay[activeDisplayID] {
            return p
        }
        return getOrCreateFallbackPanel(size: CGSize(width: OverlayCoordinator.baseWindowSize, height: OverlayCoordinator.baseWindowSize))
    }

    func activePanel(targetSize: CGSize) -> CatPanel {
        if let p = panelsByDisplay[activeDisplayID] {
            return p
        }
        return getOrCreateFallbackPanel(size: targetSize)
    }

    private func getOrCreateFallbackPanel(size: CGSize) -> CatPanel {
        if let fb = fallbackPanel { return fb }
        let p = CatPanel(size: size)
        fallbackPanel = p
        return p
    }

    /// 供回归测试与运行时统一调用：严格校验 `activeScreenInfo.id` 仍在最新 `cachedScreens` 内，消除拔屏幽灵返回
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

    /// 刷新屏幕缓存与面板池，拔除的显示器立刻标记不可渲染并移出
    func syncPanels(targetSize: CGSize) {
        cachedScreens = Self.buildCachedScreens()
        cachedVisibleFrames = cachedScreens.map(\.visibleFrame)
        cachedMainDisplayID = NSScreen.main.map(Self.displayID(of:)) ?? 0
        var aliveIDs = Set<CGDirectDisplayID>()
        var nextOthers: [CGDirectDisplayID: [(frame: CGRect, scale: CGFloat)]] = [:]
        for info in cachedScreens {
            nextOthers[info.id] = cachedScreens.filter { $0.id != info.id }.map { (frame: $0.frame, scale: $0.scale) }
        }
        otherScreensByDisplay = nextOthers

        for info in cachedScreens {
            let id = info.id
            aliveIDs.insert(id)
            if let existing = panelsByDisplay[id] {
                existing.applyContentSize(targetSize)
                existing.metalView.syncBackingScale(explicitScale: info.scale)
                existing.setRenderable(true)
                if !existing.isVisible {
                    existing.alphaValue = 0
                    existing.orderFrontRegardless()
                }
            } else {
                let p = CatPanel(size: targetSize)
                p.applyContentSize(targetSize)
                p.metalView.syncBackingScale(explicitScale: info.scale)
                p.applyOriginIfNeeded(CGPoint(x: info.frame.midX - targetSize.width * 0.5, y: info.frame.midY - targetSize.height * 0.5))
                p.alphaValue = 0
                p.setRenderable(true)
                p.orderFrontRegardless()
                panelsByDisplay[id] = p
            }
        }

        // 拔屏清理：先标不可渲染防止 renderQueue 调用 nextDrawable() 卡住 1s
        for id in Array(panelsByDisplay.keys) where !aliveIDs.contains(id) {
            if let old = panelsByDisplay.removeValue(forKey: id) {
                old.setRenderable(false)
                old.alphaValue = 0
                old.metalView.releaseDrawableMemory()
                old.orderOut(nil)
            }
        }

        // 若已有在线屏面板，自动销毁不再需要的 fallbackPanel 省显存
        if !panelsByDisplay.isEmpty, let fb = fallbackPanel {
            fb.setRenderable(false)
            fb.orderOut(nil)
            fb.metalView.releaseDrawableMemory()
            fallbackPanel = nil
        }

        // 若当前活跃屏已被拔除，清空旧引用防幽灵返回
        if let active = activeScreenInfo, !aliveIDs.contains(active.id) {
            activeScreenInfo = nil
            activeDisplayID = 0
        }
    }

    func hideInactivePanels() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, p) in panelsByDisplay where id != activeDisplayID {
            p.setRenderable(false)
            if p.alphaValue != 0 {
                p.alphaValue = 0
            }
        }
        if let active = panelsByDisplay[activeDisplayID] {
            active.setRenderable(true)
        }
        if panelsByDisplay[activeDisplayID] != nil, let fb = fallbackPanel {
            fb.setRenderable(false)
            fb.alphaValue = 0
        }
        CATransaction.commit()
    }

    func refreshScale(targetSize: CGSize) {
        for info in cachedScreens {
            guard let p = panelsByDisplay[info.id] else { continue }
            // 跳过处于隐藏态且未激活的副屏面板，避免白白分配/调整 IOSurface
            if info.id != activeDisplayID && (!p.isVisible || p.alphaValue == 0) {
                p.applyContentSize(targetSize)
                continue
            }
            p.applyContentSize(targetSize)
            p.metalView.syncBackingScale(explicitScale: info.scale)
        }
        if let fb = fallbackPanel {
            fb.applyContentSize(targetSize)
            fb.metalView.syncBackingScale(explicitScale: activeScreenInfo?.scale ?? 2.0)
        }
    }

    func releasePausedResources(orderOut: Bool) {
        cancelInactiveRelease()
        for p in panelsByDisplay.values {
            p.setRenderable(false)
            p.alphaValue = 0
            p.metalView.releaseDrawableMemory()
            if orderOut { p.orderOut(nil) }
        }
        if let fb = fallbackPanel {
            fb.setRenderable(false)
            fb.alphaValue = 0
            fb.metalView.releaseDrawableMemory()
            if orderOut { fb.orderOut(nil) }
        }
    }

    func cancelInactiveRelease() {
        inactiveReleaseWork?.cancel()
        inactiveReleaseWork = nil
    }

    /// 延迟 10s 回收非活跃副屏面板 IOSurface 显存并补 orderOut(nil)
    func scheduleInactiveRelease(isActive: @escaping () -> Bool) {
        cancelInactiveRelease()
        let work = DispatchWorkItem { [weak self] in
            guard let self, isActive() else { return }
            for (id, p) in self.panelsByDisplay where id != self.activeDisplayID && p.alphaValue == 0 {
                p.setRenderable(false)
                p.metalView.releaseDrawableMemory()
                p.orderOut(nil)
            }
            if self.panelsByDisplay[self.activeDisplayID] != nil, let fb = self.fallbackPanel {
                fb.setRenderable(false)
                fb.metalView.releaseDrawableMemory()
                fb.orderOut(nil)
                self.fallbackPanel = nil
            }
        }
        inactiveReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: work)
    }

    /// 切换活跃屏前确保目标面板处于可见与可渲染态（若之前被 10s 回收则立即重建尺寸与 orderFront）
    func activatePanel(for info: CachedScreen, targetSize: CGSize) -> CatPanel {
        setActiveScreen(info)
        let panel = activePanel(targetSize: targetSize)
        panel.applyContentSize(targetSize)
        panel.metalView.syncBackingScale(explicitScale: info.scale)
        panel.setRenderable(true)
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
        return panel
    }
}
