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
        if needsOrdering || anchor != window || !isVisible {
            if let window { order(.below, relativeTo: Int(window)) }
            else { order(.above, relativeTo: 0) }
            anchor = window
        }
        fade(to: 1, duration: fadeDuration)
    }

    func fade(to opacity: CGFloat, duration: Double, completion: (() -> Void)? = nil) {
        guard opacity != targetAlpha || duration == 0 else { return }
        targetAlpha = opacity
        fadeGeneration += 1
        let generation = fadeGeneration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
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

        let revealed = activeEntries.filter {
            $0.holdsBackdropForCapture || ($0.revealed && ($0.imageSlide == nil || $0.isShowingWindowImage))
        }
        let ordered = revealed.isEmpty ? [] : (windowServerWindows(options: .optionOnScreenOnly) ?? [])
        let fadeDuration = motionEnabled ? preferences.animationDuration : 0
        var activeDisplays = Set<CGDirectDisplayID>()
        var connectedDisplays = Set<CGDirectDisplayID>()
        for screen in NSScreen.screens {
            guard let id = displayID(screen) else { continue }
            connectedDisplays.insert(id)
            let displayFrame = flip(screen.frame, primaryHeight: primaryHeight)
            let displayEntries = revealed.filter { $0.screen == displayFrame }
            let windowIDs = Set<CGWindowID>(displayEntries.filter { !$0.isShowingWindowImage }.compactMap { entry in
                if let window = entry.windowNumber,
                   ordered.contains(where: { $0.id == window && $0.pid == entry.recovery.pid }) { return window }
                let matches = ordered.filter {
                    $0.pid == entry.recovery.pid && framesMatch($0.frame, entry.geometry.displayedFrame, tolerance: 3)
                }
                guard matches.count == 1 else { return nil }
                entry.windowNumber = matches[0].id
                return matches[0].id
            })
            // Real stashes stay above the backdrop. Opening stand-ins are already at the pop-up level.
            let targetIndex = ordered.lastIndex { windowIDs.contains($0.id) }
            guard targetIndex != nil || displayEntries.contains(where: { $0.isShowingWindowImage }) else { continue }
            activeDisplays.insert(id)
            let backdrop = focusBackdrops[id] ?? FocusBackdrop(frame: screen.visibleFrame)
            focusBackdrops[id] = backdrop
            let target = targetIndex.map { ordered[$0].id }
            let belowTarget = targetIndex.flatMap { ordered.dropFirst($0 + 1).first?.id }
            backdrop.present(in: screen.visibleFrame, behind: target, blurStrength: blurStrength, dimOpacity: dimOpacity,
                needsOrdering: target != nil && belowTarget.map(Int.init) != backdrop.windowNumber, fadeDuration: fadeDuration)
        }

        for (id, backdrop) in focusBackdrops where !activeDisplays.contains(id) {
            if fadeDuration == 0 || !connectedDisplays.contains(id) {
                focusBackdrops.removeValue(forKey: id)?.close()
            } else {
                backdrop.fade(to: 0, duration: fadeDuration) { [weak self, weak backdrop] in
                    guard let self, let backdrop, self.focusBackdrops[id] === backdrop else { return }
                    self.focusBackdrops.removeValue(forKey: id)?.close()
                }
            }
        }
    }

    func retryFocusBackdrop(for entry: StashedWindow) {
        guard preferences.blurBackground || preferences.dimBackground,
              let display = entry.display, focusBackdrops[display] == nil else { return }
        // A newly unminimized window may not be in the WindowServer list on the first pass.
        DispatchQueue.main.async { [weak self, weak entry] in
            guard let self, entry?.revealed == true, self.focusBackdrops[display] == nil else { return }
            self.updateFocusBackdrops()
        }
    }

    func clearFocusBackdrops() {
        focusBackdrops.values.forEach { $0.close() }
        focusBackdrops.removeAll()
    }
}
