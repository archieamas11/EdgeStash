import AppKit
import QuartzCore
import ScreenCaptureKit
import EdgeStashCore

// A clipped, noninteractive stand-in for animations that cannot move the real window.
@MainActor final class WindowImageSlide {
    private(set) var panel: TabPanel?
    private(set) var imageLayer: CALayer?
    private var captureTask: Task<Void, Never>?
    private var timeout: DispatchWorkItem?
    private var completion: ((Bool) -> Void)?
    private var transitionID: UUID?

    func start(from origin: CGRect, to destination: CGRect, screen: CGRect, primaryHeight: CGFloat, duration: Double,
               displayScale: CGFloat = 2, closing: Bool = false, handoffDelay: Double = 0,
               capture: @escaping () async -> CGImage?, isValid: @escaping () -> Bool,
               prepare: @escaping () throws -> Void, onArrive: (() -> Void)? = nil,
               completion: @escaping (Bool) -> Void) {
        cancel()
        let id = UUID()
        transitionID = id
        self.completion = completion
        let timeout = DispatchWorkItem { [weak self] in self?.finish(false, id: id) }
        self.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: timeout)
        captureTask = Task { @MainActor [weak self] in
            let image = await capture()
            guard !Task.isCancelled, let self, self.transitionID == id else { return }
            self.timeout?.cancel(); self.timeout = nil
            self.captureTask = nil
            let viewport = origin.union(destination).intersection(screen)
            guard let image, !viewport.isEmpty, isValid() else { self.finish(false, id: id); return }

            let panel = TabPanel(contentRect: flip(viewport, primaryHeight: primaryHeight), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = TabPanel.indicatorLevel
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
            panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.stationary, .ignoresCycle]
            let clip = NSView(frame: CGRect(origin: .zero, size: viewport.size))
            clip.wantsLayer = true
            guard let clipLayer = clip.layer else { self.finish(false, id: id); return }
            clipLayer.masksToBounds = true
            panel.contentView = clip
            let layer = CALayer()
            layer.contents = image
            layer.contentsGravity = .resize
            layer.contentsScale = max(1, displayScale)
            layer.minificationFilter = .trilinear
            layer.magnificationFilter = .linear
            func localFrame(_ frame: CGRect) -> CGRect {
                CGRect(x: frame.minX - viewport.minX, y: viewport.maxY - frame.maxY, width: frame.width, height: frame.height)
            }
            let startFrame = localFrame(origin)
            let endFrame = localFrame(destination)
            layer.frame = startFrame
            let isScaling = startFrame.size != endFrame.size
            let startOpacity: Float = isScaling && !closing ? 0.5 : 1.0
            let endOpacity: Float = isScaling && closing ? 0.0 : 1.0
            layer.opacity = startOpacity
            clipLayer.addSublayer(layer)
            self.panel = panel; self.imageLayer = layer
            panel.orderFrontRegardless(); panel.displayIfNeeded()
            do { try prepare() } catch { self.finish(false, id: id); return }
            guard self.transitionID == id else { return }

            // Interpolate layer geometry on the compositor without main-thread frame updates.
            let position = CABasicAnimation(keyPath: "position")
            position.fromValue = CGPoint(x: startFrame.midX, y: startFrame.midY)
            position.toValue = CGPoint(x: endFrame.midX, y: endFrame.midY)
            let motion = CAAnimationGroup()
            motion.duration = max(0.01, duration)
            motion.fillMode = .forwards
            motion.isRemovedOnCompletion = false
            position.duration = motion.duration
            var animations: [CAAnimation] = [position]
            if isScaling {
                let bounds = CABasicAnimation(keyPath: "bounds")
                bounds.fromValue = CGRect(origin: .zero, size: startFrame.size)
                bounds.toValue = CGRect(origin: .zero, size: endFrame.size)
                bounds.duration = motion.duration
                animations.append(bounds)
                let opacity = CABasicAnimation(keyPath: "opacity")
                opacity.fromValue = startOpacity
                opacity.toValue = endOpacity
                opacity.duration = closing ? motion.duration : motion.duration * 0.6
                opacity.fillMode = .forwards
                animations.append(opacity)
            }
            motion.animations = animations
            motion.timingFunction = closing
                ? CAMediaTimingFunction(controlPoints: 0.42, 0, 0.55, 1)
                : CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)

            // A display reconfiguration can prevent the compositor callback from arriving.
            var arrived = false
            let handoff = DispatchWorkItem { [weak self] in
                guard let self, self.transitionID == id, !arrived else { return }
                arrived = true
                let valid = isValid()
                if valid, handoffDelay > 0, let onArrive {
                    // Place the real window underneath while the stand-in holds the final frame.
                    onArrive()
                    let finalize = DispatchWorkItem { [weak self] in
                        guard let self, self.transitionID == id else { return }
                        self.finish(true, id: id)
                    }
                    self.timeout = finalize
                    DispatchQueue.main.asyncAfter(deadline: .now() + handoffDelay, execute: finalize)
                } else {
                    self.finish(valid, id: id)
                }
            }
            self.timeout = handoff
            DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration + 0.2, execute: handoff)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock {
                DispatchQueue.main.async { handoff.perform() }
            }
            layer.frame = endFrame
            layer.opacity = endOpacity
            layer.add(motion, forKey: "stashWindow")
            CATransaction.commit()
        }
    }

    private func finish(_ completed: Bool, id: UUID) {
        guard transitionID == id else { return }
        let callback = completion; completion = nil
        // Keep the last frame visible until the real window or indicator takes over.
        callback?(completed)
        if transitionID == id { cancel() }
    }

    func finishImmediately() {
        if let id = transitionID { finish(false, id: id) }
    }

    func cancel() {
        transitionID = nil
        completion = nil
        captureTask?.cancel(); captureTask = nil
        timeout?.cancel(); timeout = nil
        panel?.orderOut(nil)
        panel?.close(); panel = nil
        imageLayer?.removeAllAnimations()
        imageLayer?.removeFromSuperlayer()
        imageLayer = nil
    }

    deinit { MainActor.assumeIsolated { cancel() } }
}

func matchingCaptureWindow<Window>(_ windows: [Window], windowNumber: CGWindowID? = nil, expectedFrame: CGRect, title: String,
                                  windowID: (Window) -> CGWindowID = { _ in kCGNullWindowID },
                                  frame: (Window) -> CGRect, windowTitle: (Window) -> String?) -> Window? {
    if let windowNumber, let match = windows.first(where: { windowID($0) == windowNumber }) {
        return match
    }
    let geometry = windows.filter { framesMatch(frame($0), expectedFrame, tolerance: 3) }
    if geometry.count == 1 { return geometry[0] }
    let pool = geometry.isEmpty ? windows : geometry
    guard !title.isEmpty else { return nil }
    let named = pool.filter { windowTitle($0) == title }
    return named.count == 1 ? named[0] : nil
}

@available(macOS 14.0, *)
func captureWindowImage(pid: pid_t, windowNumber: CGWindowID?, title: String, frame: CGRect, displayScale: CGFloat) async -> CGImage? {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard !Task.isCancelled else { return nil }
        let candidates = content.windows.filter { $0.owningApplication?.processID == pid }
        // Capture metadata may lag an offscreen move or expose a different title than Accessibility.
        guard let window = matchingCaptureWindow(candidates, windowNumber: windowNumber, expectedFrame: frame, title: title,
            windowID: \.windowID, frame: \.frame, windowTitle: \.title) else { return nil }
        guard frame.width > 0, frame.height > 0 else { return nil }
        let configuration = SCStreamConfiguration()
        let pixelBudget: CGFloat = 16_000_000
        let scale = min(displayScale, 2, 4096 / max(frame.width, frame.height), sqrt(pixelBudget / (frame.width * frame.height)))
        configuration.width = max(1, Int((frame.width * scale).rounded()))
        configuration.height = max(1, Int((frame.height * scale).rounded()))
        configuration.showsCursor = false; configuration.capturesAudio = false
        configuration.ignoreShadowsSingleWindow = true; configuration.ignoreGlobalClipSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
    } catch { return nil }
}

extension AppDelegate {
    func shouldUseImageSlide(_ entry: StashedWindow, animated: Bool) -> Bool {
        if #available(macOS 14.0, *) {
            return animated && motionEnabled
                && (entry.edge == .top || (preferences.windowAnimation == .expand && entry.noteFrame != nil))
                && CGPreflightScreenCaptureAccess()
        }
        return false
    }

    @objc func enableScreenRecording() {
        guard #available(macOS 14.0, *) else { report("Window image animations require macOS 14 or later."); return }
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func compactImageFrame(for entry: StashedWindow, window: CGRect, closing: Bool = false) -> CGRect? {
        guard preferences.windowAnimation == .expand, let note = entry.noteFrame else { return nil }
        var anchor = flip(note, primaryHeight: primaryHeight).intersection(entry.screen)
        guard !anchor.isEmpty else { return nil }
        if preferences.fullEdgeIndicators {
            let length = preferences.showAppIcon ? max(48, preferences.appIconSize + 12) : 48
            if entry.edge == .left || entry.edge == .right {
                let height = min(anchor.height, length)
                anchor = CGRect(x: anchor.minX, y: anchor.midY - height / 2, width: anchor.width, height: height)
            } else {
                let width = min(anchor.width, length)
                anchor = CGRect(x: anchor.midX - width / 2, y: anchor.minY, width: width, height: anchor.height)
            }
        }
        guard let compact = compactWindowFrame(window, inside: anchor) else { return nil }
        // On close the image clears the edge before the indicator slides in from it.
        return closing ? entry.edge.hiddenFrame(compact, screen: entry.screen, sliver: 0) : compact
    }

    func revealWithImageSlide(_ entry: StashedWindow, from current: CGRect, to destination: CGRect) {
        MainActor.assumeIsolated {
            let slide = WindowImageSlide()
            entry.imageSlide = slide
            let title = attribute(entry.element, kAXTitleAttribute) as? String ?? entry.recovery.title
            let pid = entry.recovery.pid
            let windowNumber = entry.windowNumber
            let displayScale = stashDisplay(for: entry)?.backingScaleFactor ?? 2
            let compactFrame = compactImageFrame(for: entry, window: destination)
            let origin = compactFrame ?? entry.edge.hiddenFrame(destination, screen: entry.screen, sliver: 0)
            var prePositioned = false
            slide.start(from: origin, to: destination,
                screen: entry.screen, primaryHeight: primaryHeight, duration: preferences.animationDuration,
                displayScale: displayScale, handoffDelay: 0.05,
                capture: {
                    guard #available(macOS 14.0, *) else { return nil }
                    return await captureWindowImage(pid: pid, windowNumber: windowNumber, title: title, frame: current, displayScale: displayScale)
                }, isValid: { [weak self, weak entry] in
                    guard let self, let entry else { return false }
                    return self.motionEnabled && entry.scope.isActive
                        && self.compactImageFrame(for: entry, window: destination) == compactFrame
                        && self.presentationFrame(for: entry) == destination
                }, prepare: { [weak self] in
                    self?.updateFocusBackdrops()
                }, onArrive: { [weak self, weak entry] in
                    guard let self, let entry, entry.scope.isActive, !self.isSleeping, self.wakeRecoveryWork == nil else { return }
                    if (try? move(entry.element, to: destination, resize: true)) != nil {
                        prePositioned = true
                        self.focusWindow(entry)
                        entry.isHandingOff = true
                        self.updateFocusBackdrops()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self, weak entry] in
                            guard let self, let entry, entry.isHandingOff else { return }
                            self.updateFocusBackdrops()
                        }
                    }
                }, completion: { [weak self, weak entry, weak slide] completed in
                    guard let self, let entry, let slide, entry.imageSlide === slide else { return }
                    entry.isHandingOff = false
                    entry.imageSlide = nil
                    if entry.scope.isActive && !self.isSleeping && self.wakeRecoveryWork == nil {
                        if completed && prePositioned {
                            let actual = (try? frame(of: entry.element)) ?? destination
                            entry.geometry.didPresent(actual)
                            entry.monitorGeometryAfter = Date().addingTimeInterval(0.15)
                            self.schedulePinRaise()
                            self.layoutTabs()
                            self.retryFocusBackdrop(for: entry)
                            return
                        }
                        let target = completed ? destination : self.presentationFrame(for: entry)
                        self.presentRevealedWindow(entry, at: target, animated: !completed)
                        return
                    }
                    entry.revealed = false
                    self.finishHiding(entry, returnFocus: false)
                    self.layoutTabs()
                })
        }
    }

    func hideWithImageSlide(_ entry: StashedWindow, from origin: CGRect, returnFocus: Bool) {
        MainActor.assumeIsolated {
            let slide = WindowImageSlide()
            entry.imageSlide = slide
            let title = attribute(entry.element, kAXTitleAttribute) as? String ?? entry.recovery.title
            let pid = entry.recovery.pid
            let windowNumber = entry.windowNumber
            let displayScale = stashDisplay(for: entry)?.backingScaleFactor ?? 2
            var concealed = false
            let compactFrame = compactImageFrame(for: entry, window: origin, closing: true)
            let destination = compactFrame ?? entry.edge.hiddenFrame(origin, screen: entry.screen, sliver: 0)
            slide.start(from: origin, to: destination,
                screen: entry.screen, primaryHeight: primaryHeight, duration: preferences.animationDuration,
                displayScale: displayScale, closing: compactFrame != nil,
                capture: {
                    guard #available(macOS 14.0, *) else { return nil }
                    return await captureWindowImage(pid: pid, windowNumber: windowNumber, title: title, frame: origin, displayScale: displayScale)
                }, isValid: { [weak self, weak entry] in
                    guard let self, let entry else { return false }
                    return self.motionEnabled && entry.scope.isActive
                        && (compactFrame == nil || self.compactImageFrame(for: entry, window: origin, closing: true) == compactFrame)
                }, prepare: { [weak self, weak entry] in
                    guard let self, let entry, framesMatch(try frame(of: entry.element), origin) else {
                        throw StashError.message("The window changed during its transition.")
                    }
                    try self.ensureConcealed(entry)
                    entry.holdsBackdropForCapture = false
                    self.updateFocusBackdrops()
                    concealed = true
                }, completion: { [weak self, weak entry, weak slide] _ in
                    guard let self, let entry, let slide, entry.imageSlide === slide else { return }
                    entry.imageSlide = nil
                    if !concealed {
                        self.conceal(entry, from: (try? frame(of: entry.element)) ?? origin,
                            animated: entry.scope.isActive, returnFocus: returnFocus)
                    } else {
                        self.finishHiding(entry, returnFocus: returnFocus)
                        self.layoutTabs()
                    }
                })
        }
    }
}
