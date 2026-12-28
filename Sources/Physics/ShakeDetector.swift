import Foundation

/// 摇晃识别器（通过折返链区分轻柔晃动 `soft` 与剧烈摇晃 `hard`，热路径复用缓冲零分配）
final class ShakeDetector {
    enum Kind { case none, soft, hard }

    private struct Stroke {
        var len: Float
        var dur: Float
        var path: Float
        var ux: Float
        var uy: Float
        var t0: Double
        var t1: Double
        var mx: Float
        var my: Float
    }

    private var strokes: [Stroke] = []
    private var chainScratch: [Stroke] = []
    private var softScratch: [Stroke] = []
    private var lastX: Float = 0, lastY: Float = 0, hasLast = false
    private var px: Float = 0, py: Float = 0, pt: Double = 0
    private var ex: Float = 0, ey: Float = 0, et: Double = 0
    private var path: Float = 0, pathE: Float = 0

    init() {
        strokes.reserveCapacity(26)
        chainScratch.reserveCapacity(24)
        softScratch.reserveCapacity(16)
    }

    func reset() {
        strokes.removeAll(keepingCapacity: true)
        hasLast = false
    }

    func add(x: Float, y: Float, timeMs: Double) -> Bool {
        if !hasLast {
            hasLast = true
            lastX = x; lastY = y
            px = x; py = y; pt = timeMs
            ex = x; ey = y; et = timeMs
            path = 0; pathE = 0
            return false
        }
        let stepSq = (x - lastX) * (x - lastX) + (y - lastY) * (y - lastY)
        if stepSq < 6.25 {
            let exdx = ex - px, eydy = ey - py
            if exdx * exdx + eydy * eydy < 16.0 { pt = timeMs }
            return false
        }
        let stepDist = sqrt(stepSq)
        lastX = x; lastY = y
        path += stepDist

        let dx = ex - px, dy = ey - py
        let segLen = hypot(dx, dy)
        if segLen < 4 {
            ex = x; ey = y; et = timeMs; pathE = path
            return false
        }
        let proj = ((x - ex) * dx + (y - ey) * dy) / segLen
        if proj >= 0 {
            ex = x; ey = y; et = timeMs; pathE = path
            return false
        }
        if -proj < max(5.0, 0.1 * segLen) {
            return false
        }
        let dur = max(0.004, Float((et - pt) / 1000.0))
        strokes.append(Stroke(
            len: segLen, dur: dur, path: pathE,
            ux: dx / segLen, uy: dy / segLen,
            t0: pt, t1: et,
            mx: (ex + px) * 0.5, my: (ey + py) * 0.5
        ))
        if strokes.count > 24 { strokes.removeFirst() }
        let tailPath = path - pathE
        px = ex; py = ey; pt = et
        ex = x; ey = y; et = timeMs
        let d = max(hypot(x - px, y - py), tailPath)
        path = d; pathE = d
        return true
    }

    private func buildChain(minLen: Float, maxDur: Float) {
        chainScratch.removeAll(keepingCapacity: true)
        for s in strokes.reversed() {
            if s.len < minLen || s.dur > maxDur { break }
            if s.path / s.len > 1.27 + (s.len < 32 ? 4.5 : 1.5) / s.len { break }
            if let prev = chainScratch.last {
                if s.ux * prev.ux + s.uy * prev.uy > -0.78 { break }
                if prev.t0 - s.t1 > 60 { break }
            }
            chainScratch.append(s)
        }
    }

    private static func evenness(_ list: [Stroke], count: Int) -> Float {
        guard count > 0, count <= list.count else { return 0 }
        var mn = list[0].len
        var mx = mn
        for i in 1..<count {
            let l = list[i].len
            if l < mn { mn = l }
            if l > mx { mx = l }
        }
        return mx > 0 ? mn / mx : 0
    }

    func read(nowMs: Double) -> Kind {
        buildChain(minLen: 7, maxDur: 0.6)
        guard let first = chainScratch.first, nowMs - first.t1 < 420 else { return .none }

        // 重摇 hard: 4 次折返, within 1.0s, 单段 >= 55px, 总速 >= 1100px/s, 单段 >= 420px/s, even >= 0.25
        if chainScratch.count >= 4 {
            var sumLen: Float = 0
            var sumDur: Float = 0
            var allFast = true
            for i in 0..<4 {
                let s = chainScratch[i]
                sumLen += s.len
                sumDur += s.dur
                if s.len / max(s.dur, 0.001) < 420.0 { allFast = false }
            }
            if sumDur <= 1.0,
               sumLen / 4.0 >= 55.0,
               sumLen / max(sumDur, 0.001) >= 1100.0,
               allFast,
               Self.evenness(chainScratch, count: 4) >= 0.25 {
                return .hard
            }
        }

        // 轻摇 soft: 3 次折返, 0.45..2.6s, len 7..200, dur 0.06..0.36, 速度 40..1100px/s, even >= 0.3
        softScratch.removeAll(keepingCapacity: true)
        for s in chainScratch {
            if nowMs - s.t0 < 2600 && s.len <= 200 && s.dur >= 0.06 {
                softScratch.append(s)
            } else {
                break
            }
        }
        let sCount = softScratch.count
        if sCount >= 3 {
            var sumLen: Float = 0
            var sumDur: Float = 0
            for i in 0..<sCount {
                sumLen += softScratch[i].len
                sumDur += softScratch[i].dur
            }
            let avgSpeed = sumLen / max(sumDur, 0.001)
            let twoLen = softScratch[0].len + softScratch[1].len
            let twoDur = softScratch[0].dur + softScratch[1].dur
            let twoSpeed = twoLen / max(twoDur, 0.001)
            let spanSec = (nowMs - softScratch[sCount - 1].t0) / 1000.0
            let drift = hypot(softScratch[0].mx - softScratch[2].mx, softScratch[0].my - softScratch[2].my)
            if spanSec >= 0.45,
               sumDur / Float(sCount) <= 0.36,
               avgSpeed >= 40.0 && avgSpeed < 1100.0,
               twoSpeed < 1100.0,
               Self.evenness(softScratch, count: 3) >= 0.3,
               drift < 1.1 * (sumLen / Float(sCount)) {
                return .soft
            }
        }
        return .none
    }
}
