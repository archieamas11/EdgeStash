import Foundation
import CoreGraphics

public struct HoverIntent<ID: Hashable> {
    private var candidate: ID?
    private var enteredAt = 0.0
    private var stillness = PointerStillness()
    private var blockedRegion: CGRect?
    public var isWaiting: Bool { candidate != nil }
    public var isBlocking: Bool { blockedRegion != nil }

    public init() {}

    public mutating func cancel(blocking region: CGRect? = nil) {
        candidate = nil; blockedRegion = region
    }

    public mutating func clearBlockedIfOutside(_ pointer: CGPoint) {
        if let region = blockedRegion, !region.contains(pointer) {
            blockedRegion = nil
        }
    }

    public func remainingDelay(now: Double, delay: Double, stationaryDelay: Double?) -> Double? {
        guard candidate != nil else { return nil }
        let dwell = max(0, delay - (now - enteredAt))
        guard let stationaryDelay else { return dwell }
        return max(dwell, stillness.peekRemainingDelay(now: now, delay: stationaryDelay))
    }

    public mutating func target(pointer: CGPoint, targets: [(id: ID, frame: CGRect)], now: Double,
                                delay: Double, transitioning: Bool, mouseDown: Bool,
                                stationaryDelay: Double? = nil) -> ID? {
        if let region = blockedRegion {
            if region.contains(pointer) { candidate = nil; return nil }
            blockedRegion = nil
        }
        guard !transitioning, !mouseDown, let hit = targets.first(where: { $0.frame.contains(pointer) }) else {
            candidate = nil; return nil
        }
        if candidate != hit.id {
            candidate = hit.id; enteredAt = now
            stillness = PointerStillness()
        }
        let cursorReady = stationaryDelay.map { stillness.remainingDelay(pointer: pointer, now: now, delay: $0) == 0 } ?? true
        guard cursorReady, now - enteredAt >= delay else { return nil }
        cancel(blocking: hit.frame.insetBy(dx: -2, dy: -2))
        return hit.id
    }
}

public struct PointerLeaveIntent {
    private var leftAt: Double?
    private var stillness = PointerStillness()

    public init() {}

    public mutating func remainingDelay(pointer: CGPoint, now: Double, hideDelay: Double,
                                        stationaryDelay: Double?) -> Double {
        if leftAt == nil { leftAt = now }
        let leaveDelay = hideDelay - (now - (leftAt ?? now))
        guard let stationaryDelay else { return max(0, leaveDelay) }
        return max(0, leaveDelay, stillness.remainingDelay(pointer: pointer, now: now, delay: stationaryDelay))
    }
}

private struct PointerStillness {
    private var anchor: (point: CGPoint, time: Double)?

    mutating func remainingDelay(pointer: CGPoint, now: Double, delay: Double) -> Double {
        // Measure from a fixed anchor so slow movement accumulates while small jitter is ignored.
        if anchor.map({ hypot(pointer.x - $0.point.x, pointer.y - $0.point.y) >= 2 }) != false {
            anchor = (pointer, now)
        }
        return max(0, delay - (now - (anchor?.time ?? now)))
    }

    func peekRemainingDelay(now: Double, delay: Double) -> Double {
        guard let anchor else { return max(0, delay) }
        return max(0, delay - (now - anchor.time))
    }
}
