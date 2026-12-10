import AppKit
import QuartzCore
import EdgeStashCore

/// A noninteractive window immediately behind the revealed windows on one display.
final class FocusBackdrop: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private let blur = NSVisualEffectView()
    private let dim = NSView()
    private var anchor: CGWindowID?
    private var targetAlpha: CGFloat = 0
    private var fadeGeneration = 0
    var isFadingOut: Bool { targetAlpha == 0 }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .normal
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 0
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        collectionBehavior = [.stationary, .ignoresCycle]

        let content = NSView(frame: CGRect(origin: .zero, size: frame.size))
        blur.frame = content.bounds
        blur.autoresizingMask = [.width, .height]
        blur.blendingMode = .behindWindow
        blur.material = .hudWindow
        blur.state = .active
        content.addSubview(blur)

        dim.frame = content.bounds
        dim.autoresizingMask = [.width, .height]
        dim.wantsLayer = true
        dim.layer?.backgroundColor = NSColor.black.cgColor
        content.addSubview(dim)
        contentView = content
    }

    required init?(coder: NSCoder) { nil }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present(in frame: CGRect, behind window: CGWindowID?, blurStrength: Double, dimOpacity: Double,
                 needsOrdering: Bool, fadeDuration: Double) {
        if self.frame != frame { setFrame(frame, display: false) }
        if blur.alphaValue != blurStrength { blur.alphaValue = blurStrength }
        blur.isHidden = blurStrength == 0
        if dim.alphaValue != dimOpacity { dim.alphaValue = dimOpacity }
        dim.isHidden = dimOpacity == 0
        place(behind: window, needsOrdering: needsOrdering)
        fade(to: 1, duration: fadeDuration)
    }

    func place(behind window: CGWindowID?, needsOrdering: Bool) {
        guard needsOrdering || anchor != window || !isVisible else { return }
        if let window { order(.below, relativeTo: Int(window)) }
        else { orderFrontRegardless() }
        anchor = window
    }

    func fade(to opacity: CGFloat, duration: Double, completion: (() -> Void)? = nil) {
        if duration <= 0 {
            let changed = targetAlpha != opacity || alphaValue != opacity
            targetAlpha = opacity
            if changed {
                fadeGeneration += 1
                alphaValue = opacity
            }
            completion?()
            return
        }
        guard opacity != targetAlpha else { return }
        targetAlpha = opacity
        fadeGeneration += 1
        let generation = fadeGeneration
        let curve = opacity > 0
            ? CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            : CAMediaTimingFunction(controlPoints: 0.42, 0, 0.55, 1)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = curve
            animator().alphaValue = opacity
        } completionHandler: { [weak self] in
            guard self?.fadeGeneration == generation else { return }
            completion?()
        }
    }
}

extension AppDelegate {
    func updateFocusBackdrops() {
        let blurStrength = preferences.blurBackground && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            ? preferences.backgroundBlur / 100 : 0
        let dimOpacity = preferences.dimBackground ? preferences.backgroundOpacity / 100 : 0
        guard !isSleeping, blurStrength > 0 || dimOpacity > 0 else {
            clearFocusBackdrops()
            return
        }

        let active = activeEntries
        let revealed = active.filter {
            $0.holdsBackdropForCapture || ($0.revealed && ($0.imageSlide == nil || $0.isShowingWindowImage))
        }
        guard !revealed.isEmpty || !focusBackdrops.isEmpty else { return }
        let ordered = windowServerWindows(options: .optionOnScreenOnly) ?? []
        let fadeDuration = motionEnabled ? preferences.animationDuration : 0
        var connectedDisplays = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            guard let id = displayID(screen) else { continue }
            connectedDisplays.insert(id)
            let displayFrame = flip(screen.frame, primaryHeight: primaryHeight)
            let displayWindows = ordered.filter { !$0.frame.intersection(displayFrame).isEmpty }

            func realWindowIDs(for entries: [StashedWindow]) -> Set<CGWindowID> {
                Set(entries.compactMap { entry in
                    if let window = entry.windowNumber,
                       displayWindows.contains(where: { $0.id == window && $0.pid == entry.recovery.pid }) { return window }
                    let currentFrame = entry.animation == nil ? entry.geometry.displayedFrame : (try? frame(of: entry.element))
                    guard let currentFrame else { return nil }
                    let matches = displayWindows.filter { $0.pid == entry.recovery.pid && framesMatch($0.frame, currentFrame, tolerance: 3) }
                    guard matches.count == 1 else { return nil }
                    entry.windowNumber = matches[0].id
                    return matches[0].id
                })
            }

            func layerPlacement(under ids: Set<CGWindowID>, backdrop: FocusBackdrop) -> (CGWindowID?, Bool) {
                if let index = displayWindows.lastIndex(where: { ids.contains($0.id) }) {
                    let below = displayWindows.dropFirst(index + 1).first
                    return (displayWindows[index].id, below.map { Int($0.id) } != backdrop.windowNumber)
                }
                return (nil, displayWindows.first.map { Int($0.id) } != backdrop.windowNumber)
            }

            let displayEntries = revealed.filter { $0.screen == displayFrame }
            let realStashes = realWindowIDs(for: displayEntries.filter { !$0.isShowingWindowImage || $0.isHandingOff })
            if !realStashes.isEmpty || displayEntries.contains(where: { $0.isShowingWindowImage }) {
                let backdrop = focusBackdrops[id] ?? FocusBackdrop(frame: screen.visibleFrame)
                focusBackdrops[id] = backdrop
                let (anchor, needsOrdering) = layerPlacement(under: realStashes, backdrop: backdrop)
                backdrop.present(in: screen.visibleFrame, behind: anchor, blurStrength: blurStrength, dimOpacity: dimOpacity,
                    needsOrdering: needsOrdering, fadeDuration: fadeDuration)
            } else if let backdrop = focusBackdrops[id] {
                if displayEntries.contains(where: { $0.holdsBackdropForCapture || $0.revealed }) { continue }
                if fadeDuration == 0 {
                    focusBackdrops.removeValue(forKey: id)?.close()
                } else {
                    // Keep a real closing window above the effect while it is still moving.
                    // Snapshot windows already sit above the normal window level.
                    let closing = active.filter { $0.screen == displayFrame && !$0.revealed && $0.animation != nil }
                    let (anchor, needsOrdering) = layerPlacement(under: realWindowIDs(for: closing), backdrop: backdrop)
                    backdrop.place(behind: anchor, needsOrdering: needsOrdering)
                    backdrop.fade(to: 0, duration: fadeDuration * 0.85) { [weak self, weak backdrop] in
                        guard let self, let backdrop, self.focusBackdrops[id] === backdrop else { return }
                        self.focusBackdrops.removeValue(forKey: id)?.close()
                    }
                }
            }
        }

        for id in Set(focusBackdrops.keys).subtracting(connectedDisplays) {
            focusBackdrops.removeValue(forKey: id)?.close()
        }
    }

    @discardableResult
    func retryFocusBackdrop(for entry: StashedWindow) -> Bool {
        guard preferences.blurBackground || preferences.dimBackground,
              let display = entry.display, focusBackdrops[display]?.isFadingOut != false else { return false }
        // WindowServer can report a moving window one frame after its Accessibility move.
        DispatchQueue.main.async { [weak self, weak entry] in
            guard let self, entry?.revealed == true, self.focusBackdrops[display]?.isFadingOut != false else { return }
            self.updateFocusBackdrops()
        }
        return true
    }

    func clearFocusBackdrops() {
        focusBackdrops.values.forEach { $0.close() }
        focusBackdrops.removeAll()
    }
}
