import AppKit
import QuartzCore

/// 浮窗调度与基础鼠标追随器（Phase 2 跑通紧致多屏浮窗、跨屏重建 CADisplayLink 与动态 DPI）
final class OverlayCoordinator: NSObject {
    static let baseWindowSize: CGFloat = 240.0
    static let baseViewHalfLogic: Float = 104.0
    static let baseCenterOffsetY: Float = -34.0

    let panel: CatPanel
    private let solver = SkeletonSolver()
    private let solvedFrame = SolvedCatFrame()

    private var displayLink: CADisplayLink?
    private var lastTime: CFTimeInterval = 0
    private var clock: Float = 0
    private var walkPhase: Float = 0
    private var idleTime: Float = 0

    // 简易平滑追踪状态（Phase 3 将替换为完整 Follower 状态机）
    private var catPos = CGPoint.zero
    private var yaw: Float = -0.75
    private var yawVel: Float = 0
    private var isWalking = false
    private var currentHz: Float = 60
    private var observers: [NSObjectProtocol] = []
    private(set) var running = false

    var onScaleChanged: (() -> Void)?

    override init() {
        let sz = CGSize(width: Self.baseWindowSize, height: Self.baseWindowSize)
        self.panel = CatPanel(size: sz)
        super.init()
    }

    func start() {
        guard !running else { return }
        running = true
        lastTime = 0
        let m = NSEvent.mouseLocation
        catPos = CGPoint(x: m.x + 52, y: m.y - 24)
        updateWindowFrame()
        panel.orderFrontRegardless()
        registerScreenObservers()
        rebuildDisplayLink()
    }

    func stop() {
        guard running else { return }
        running = false
        displayLink?.invalidate()
        displayLink = nil
        for obs in observers { NotificationCenter.default.removeObserver(obs) }
        observers.removeAll()
        panel.orderOut(nil)
    }

    func refreshScale() {
        let s = CGFloat(Preferences.shared.scale / 1.16)
        let side = (Self.baseWindowSize * s).rounded(.up)
        let sz = CGSize(width: side, height: side)
        if panel.frame.size != sz {
            panel.setContentSize(sz)
            panel.metalView.frame = CGRect(origin: .zero, size: sz)
            panel.metalView.syncBackingScale()
        }
        updateWindowFrame()
        onScaleChanged?()
    }

    private func registerScreenObservers() {
        let nc = NotificationCenter.default
        let obs1 = nc.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification, object: panel, queue: .main) { [weak self] _ in
            self?.panel.metalView.syncBackingScale()
        }
        // 修复开源项目混搭刷新率短板：跨屏时重建 CADisplayLink
        let obs2 = nc.addObserver(forName: NSWindow.didChangeScreenNotification, object: panel, queue: .main) { [weak self] _ in
            guard let self, self.running else { return }
            self.panel.metalView.syncBackingScale()
            self.rebuildDisplayLink()
        }
        observers = [obs1, obs2]
    }

    private func rebuildDisplayLink() {
        displayLink?.invalidate()
        let dl = panel.displayLink(target: self, selector: #selector(onFrame(_:)))
        let maxHz = Float(panel.screen?.maximumFramesPerSecond ?? 60)
        currentHz = min(120, max(60, maxHz))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: currentHz, preferred: currentHz)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    private func updateWindowFrame() {
        let sz = panel.frame.size
        let k = sz.width / CGFloat(Self.baseViewHalfLogic * 2.0)
        // 让逻辑坐标 (0, 0) 脚底点精确落在 catPos
        let origin = CGPoint(
            x: catPos.x - sz.width * 0.5,
            y: catPos.y - (sz.height * 0.5 + CGFloat(Self.baseCenterOffsetY) * k)
        )
        if origin != panel.frame.origin {
            panel.setFrameOrigin(origin)
        }
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = Float(lastTime == 0 ? (1.0 / 60.0) : min(0.05, now - lastTime))
        lastTime = now
        clock += dt

        let mouse = NSEvent.mouseLocation
        let prefs = Preferences.shared
        let k = CGFloat(prefs.scale)
        let offsetDist: CGFloat = 46.0 * k
        let dx = mouse.x - catPos.x
        let dy = mouse.y - catPos.y
        let dist = hypot(dx, dy)

        if dist > offsetDist + 10 {
            let pull = (1.0 - exp(-9.5 * dt))
            let targetX = mouse.x - (dx / dist) * offsetDist
            let targetY = mouse.y - (dy / dist) * offsetDist
            catPos.x += (targetX - catPos.x) * CGFloat(pull)
            catPos.y += (targetY - catPos.y) * CGFloat(pull)
            let wantedYaw = atan2(Float(dx), Float(-dy) / CatMath.sinElev)
            let diff = CatMath.wrapAngle(wantedYaw - yaw)
            let omega: Float = 21.0
            yawVel += (omega * omega * diff - 2.0 * omega * yawVel) * dt
            yawVel = CatMath.clamp(yawVel, -17.0, 17.0)
            yaw = CatMath.wrapAngle(yaw + yawVel * dt)
            idleTime = 0
            isWalking = true
            walkPhase += dt * 1.45
        } else {
            idleTime += dt
            if idleTime > 0.25 { isWalking = false }
            // 静止稍微转向正前微侧
            if idleTime > 0.6 {
                let targetYaw: Float = cos(yaw) < 0 ? -0.65 : 0.65
                let diff = CatMath.wrapAngle(targetYaw - yaw)
                yaw = CatMath.wrapAngle(yaw + diff * (1.0 - exp(-5.0 * dt)))
            }
        }

        updateWindowFrame()
        panel.metalView.syncBackingScale()

        let pose = isWalking ? CatPose.walkPreview(phase: walkPhase, yaw: yaw) : CatPose.idlePreview(time: clock, yaw: yaw)
        solver.solve(pose: pose, coat: prefs.coat.config, renderScale: prefs.scale, highDetail: false, out: solvedFrame)
        solvedFrame.uniforms.viewScale = V4(Self.baseViewHalfLogic, Self.baseViewHalfLogic, 0.0, Self.baseCenterOffsetY)
        CatRenderer.shared.draw(solvedFrame, in: panel.metalView.metalLayer)

        // 自适应降帧节能
        let maxHz = Float(panel.screen?.maximumFramesPerSecond ?? 60)
        let targetHz: Float = (idleTime > 1.5) ? 15 : min(120, max(60, maxHz))
        if abs(targetHz - currentHz) > 0.5 {
            currentHz = targetHz
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(15, targetHz), maximum: targetHz, preferred: targetHz)
        }
    }
}
