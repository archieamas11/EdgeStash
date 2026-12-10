import CoreGraphics
import EdgeStashCore

func checkHoverIntent() {
    var hover = HoverIntent<String>()
    let a = (id: "a", frame: CGRect(x: 0, y: 100, width: 48, height: 48))
    let b = (id: "b", frame: CGRect(x: 0, y: 160, width: 48, height: 48))
    func hit(_ point: CGPoint, time: Double, targets: [(id: String, frame: CGRect)], transitioning: Bool = false, down: Bool = false, delay: Double = 0) -> String? {
        hover.target(pointer: point, targets: targets, now: time, delay: delay, transitioning: transitioning, mouseDown: down)
    }
    precondition(hit(CGPoint(x: 10, y: 110), time: 0, targets: [a, b]) == "a")
    precondition(hit(CGPoint(x: 30, y: 125), time: 1, targets: [a, b]) == nil,
        "Moving more than eight points inside a note must not rearm a reveal")
    precondition(hit(CGPoint(x: 30, y: 125), time: 2, targets: [(id: "b", frame: a.frame)]) == nil,
        "A changed target beneath the pointer must not open without a deliberate exit")
    precondition(hit(CGPoint(x: 10, y: 170), time: 3, targets: [b], transitioning: true) == nil,
        "An unfinished slide must not trigger another hover reveal")
    precondition(hit(CGPoint(x: 10, y: 170), time: 4, targets: [b], down: true) == nil,
        "Dragging a sticky note must not reveal it")
    precondition(hit(CGPoint(x: 10, y: 170), time: 5, targets: [b], delay: 0.2) == nil)
    precondition(hit(CGPoint(x: 10, y: 170), time: 5.21, targets: [b], delay: 0.2) == "b")
    precondition(hit(CGPoint(x: 10, y: 170), time: 6, targets: [b]) == nil)
    _ = hit(CGPoint(x: 100, y: 200), time: 7, targets: [b])
    precondition(hit(CGPoint(x: 10, y: 170), time: 8, targets: [b]) == "b",
        "Leaving and entering a note must allow a new reveal")
    print("Passed hover exit/reentry, target replacement, dwell, slide serialization, and drag suppression checks.")

    var leave = PointerLeaveIntent()
    func remaining(x: CGFloat, time: Double, delay: Double = 0.35, pause: Double? = 0.18) -> Double {
        leave.remainingDelay(pointer: CGPoint(x: x, y: 0), now: time, hideDelay: delay, stationaryDelay: pause)
    }
    precondition(remaining(x: 0, time: 0) == 0.35)
    precondition(remaining(x: 3, time: 0.23) > 0)
    precondition(remaining(x: 4, time: 0.31) > 0, "One point of jitter must not re-anchor the cursor")
    precondition(remaining(x: 5, time: 0.38) > 0, "Slow movement must accumulate and reset the stationary delay")
    precondition(remaining(x: 5, time: 0.55) > 0)
    precondition(remaining(x: 5, time: 0.57) == 0)
    leave = PointerLeaveIntent()
    precondition(remaining(x: 0, time: 1, delay: 0) == 0.18)
    precondition(remaining(x: 1, time: 1.19, delay: 0) == 0, "Jitter must not indefinitely hold a stash open")
    leave = PointerLeaveIntent()
    precondition(remaining(x: 0, time: 2, delay: 0, pause: nil) == 0)
    leave = PointerLeaveIntent()
    precondition(remaining(x: 0, time: 0, delay: 0, pause: 0.035) == 0.035)
    precondition(remaining(x: 0, time: 0.036, delay: 0, pause: 0.035) == 0)
    print("Passed pointer leave checks for stationary timing, movement, jitter, and unchanged immediate dismissal.")

    hover.cancel()
    func stationaryHover(_ x: CGFloat, _ y: CGFloat, at time: Double, delay: Double = 0.10, pause: Double = 0.18) -> String? {
        hover.target(pointer: CGPoint(x: x, y: y), targets: [a, b], now: time, delay: delay,
                     transitioning: false, mouseDown: false, stationaryDelay: pause)
    }
    precondition(stationaryHover(10, 110, at: 0) == nil)
    precondition(stationaryHover(13, 110, at: 0.12) == nil, "Movement must restart the stationary timer after the reveal delay")
    precondition(stationaryHover(14, 110, at: 0.22) == nil, "Small jitter must keep waiting until the stationary delay expires")
    precondition(stationaryHover(14, 110, at: 0.31) == "a", "Small jitter must not extend the wait")
    precondition(stationaryHover(10, 170, at: 0.40, delay: 0.50) == nil)
    precondition(stationaryHover(10, 170, at: 0.62, delay: 0.50) == nil, "The full reveal delay must still apply")
    precondition(stationaryHover(10, 170, at: 0.92, delay: 0.50) == "b")
    hover.cancel()
    precondition(stationaryHover(10, 110, at: 1.0, delay: 0) == nil)
    precondition(stationaryHover(10, 170, at: 1.3, delay: 0) == nil, "Changing indicators must restart the stationary timer")
    precondition(stationaryHover(10, 170, at: 1.5, delay: 0) == "b")
    hover.cancel()
    precondition(stationaryHover(10, 110, at: 0, delay: 0, pause: 0.025) == nil)
    precondition(stationaryHover(10, 110, at: 0.026, delay: 0, pause: 0.025) == "a")
    precondition(hover.isBlocking, "Triggering hover must record a blocked region")
    hover.clearBlockedIfOutside(CGPoint(x: 10, y: 110))
    precondition(hover.isBlocking, "Pointer inside blocked region must keep it active")
    hover.clearBlockedIfOutside(CGPoint(x: 200, y: 200))
    precondition(!hover.isBlocking, "Pointer outside blocked region must clear it")
    _ = hover.target(pointer: CGPoint(x: 10, y: 110), targets: [a], now: 10.0, delay: 0.25, transitioning: false, mouseDown: false)
    if let rem = hover.remainingDelay(now: 10.1, delay: 0.25, stationaryDelay: nil) {
        precondition(abs(rem - 0.15) < 0.001, "Remaining hover delay must report exact dwell time")
    } else { preconditionFailure("Waiting hover intent must report remaining delay") }
    print("Passed stationary hover checks for movement, jitter, indicator changes, and concurrent reveal delay.")
}
