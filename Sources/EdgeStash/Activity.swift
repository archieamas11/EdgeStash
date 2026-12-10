import AppKit
import ApplicationServices
import EdgeStashCore

final class OutsideClickOverlay: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(onClick: @escaping () -> Void) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = false
        hasShadow = false
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        collectionBehavior = [.stationary, .ignoresCycle]
        contentView = Surface(onClick: onClick)
    }

    required init?(coder: NSCoder) { nil }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private final class Surface: NSView {
        let onClick: () -> Void

        init(onClick: @escaping () -> Void) {
            self.onClick = onClick
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}
        override func rightMouseDown(with event: NSEvent) {}
        override func otherMouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) { onClick() }
        override func rightMouseUp(with event: NSEvent) { onClick() }
        override func otherMouseUp(with event: NSEvent) { onClick() }
    }

    static func frames(in screen: CGRect, excluding openings: [CGRect]) -> [CGRect] {
        openings.reduce([screen]) { regions, opening in
            regions.flatMap { region -> [CGRect] in
                let cut = region.intersection(opening)
                guard !cut.isEmpty else { return [region] }
                return [
                    CGRect(x: region.minX, y: region.minY, width: region.width, height: cut.minY - region.minY),
                    CGRect(x: region.minX, y: cut.maxY, width: region.width, height: region.maxY - cut.maxY),
                    CGRect(x: region.minX, y: cut.minY, width: cut.minX - region.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: region.maxX - cut.maxX, height: cut.height)
                ].filter { !$0.isEmpty }
            }
        }
    }
}

extension AppDelegate {
    func stopActivity() {
        outsideClickClosing = nil
        clearOutsideClickOverlays()
        timer?.invalidate(); timer = nil; pollingInterval = nil
        missionControlTimer?.invalidate(); missionControlTimer = nil; isMissionControlActive = false
        pointerWork?.cancel(); pointerWork = nil; pointerWorkDeadline = nil
        raiseWork?.cancel(); raiseWork = nil
        wakeRecoveryWork?.cancel(); wakeRecoveryWork = nil
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalMouseMonitor = nil; localMouseMonitor = nil
        removeFocusObserver(); stopEscape()
    }

    func updateActivity() {
        guard !isSleeping, !entries.isEmpty else { stopActivity(); return }
        updateOutsideClickOverlays()
        if isMissionControlActive {
            if missionControlTimer == nil {
                let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.checkMissionControl() }
                timer.tolerance = 0.03
                missionControlTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            missionControlTimer?.invalidate(); missionControlTimer = nil
        }
        if globalMouseMonitor == nil {
            let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in self?.pointerChanged(event) }
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                self?.pointerChanged(event); return event
            }
        }
        let hasRevealed = entries.contains(where: { $0.revealed })
        let interval = hasRevealed ? 0.12 : 0.5
        if pollingInterval != interval {
            timer?.invalidate(); pollingInterval = interval
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
            timer.tolerance = hasRevealed ? 0.03 : 0.15
            self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        }
        configureFocusObserver()
        if preferences.dismissMode == .escape, escapeTap == nil, AXIsProcessTrusted() { configureEscape() }
        if hasRevealed || hoverIntent.isWaiting { requestPointerTick() }
    }

    func pointerChanged(_ event: NSEvent) {
        guard !isSleeping, !isMissionControlActive, wakeRecoveryWork == nil else { return }
        let point = NSEvent.mouseLocation
        // Fast path: ignore mouse movement when idle and away from all visible indicators.
        if event.type == .mouseMoved && !entries.contains(where: { $0.revealed }) && !hoverIntent.isWaiting {
            hoverIntent.clearBlockedIfOutside(point)
            guard preferences.openOnHover, pointerNearVisibleIndicator(point) else { return }
        }
        switch event.type {
        case .leftMouseDown:
            draggedEntry = nil; dragEndedAt = nil
            dragCandidate = activeEntries.first(where: { $0.revealed && !$0.isTransitioning
                && flip($0.geometry.displayedFrame, primaryHeight: primaryHeight).contains(point) && stashHasFocus($0) })
        case .leftMouseDragged:
            if let dragCandidate { draggedEntry = dragCandidate; dragEndedAt = nil }
        case .leftMouseUp:
            dragCandidate = nil
            dragEndedAt = Date()
        default: break
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            let targets = outsideClickTargets(at: point)
            // Let the outside click reach its destination before checking who owns focus.
            if !targets.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isSleeping, !self.isMissionControlActive, self.wakeRecoveryWork == nil,
                          self.cursorModeDismissesOnClick else { return }
                    for entry in targets where entry.revealed && entry.scope.isActive && self.entries.contains(where: { $0 === entry }) {
                        self.perform { try self.hide(entry) }
                    }
                }
            }
        }
        requestPointerTick()
        if event.type == .leftMouseDown || event.type == .leftMouseUp { schedulePinRaise() }
    }

    private var cursorModeDismissesOnClick: Bool {
        preferences.dismissMode == .pointerLeaves && !preferences.waitForStationaryCursor
    }

    func outsideClickTargets(at point: CGPoint) -> [StashedWindow] {
        guard !isSleeping, !isMissionControlActive, wakeRecoveryWork == nil, cursorModeDismissesOnClick else { return [] }
        let active = activeEntries
        // Indicator clicks keep stacks stable while revealing or cycling another window.
        if active.contains(where: { $0.tab.containsInteractivePoint(point) }) { return [] }
        return active.filter { entry in
            guard entry.revealed else { return false }
            if entry.isTransitioning && entry.revealTriggerFrame?.contains(point) == true { return false }
            let frame = entry.isTransitioning
                ? ((entry.animation != nil ? try? frame(of: entry.element) : nil) ?? presentationFrame(for: entry))
                : entry.geometry.displayedFrame
            return !flip(frame, primaryHeight: primaryHeight).contains(point)
        }
    }

    func updateOutsideClickOverlays() {
        guard preferences.dismissMode == .outsideClick, !isSleeping, !isMissionControlActive,
              wakeRecoveryWork == nil, displayRecoveryWork == nil else { clearOutsideClickOverlays(); return }
        let revealed = activeEntries.filter(\.revealed)
        guard !revealed.isEmpty || outsideClickClosing != nil else { clearOutsideClickOverlays(); return }

        // Leave real windows exposed, while the overlays sit above ordinary background windows.
        var openings = revealed.flatMap { entry -> [CGRect] in
            let current = entry.isTransitioning ? (try? frame(of: entry.element)) ?? presentationFrame(for: entry) : entry.geometry.displayedFrame
            let displayed = flip(current, primaryHeight: primaryHeight)
            guard entry.isTransitioning else { return [displayed] }
            return [displayed, flip(presentationFrame(for: entry), primaryHeight: primaryHeight)]
        }
        if NSApp.isActive, let settings = settingsController?.window, settings.isVisible { openings.append(settings.frame) }
        let frames = NSScreen.screens.flatMap { OutsideClickOverlay.frames(in: $0.visibleFrame, excluding: openings) }
        while outsideClickOverlays.count > frames.count { outsideClickOverlays.removeLast().close() }
        for (index, frame) in frames.enumerated() {
            if index == outsideClickOverlays.count {
                outsideClickOverlays.append(OutsideClickOverlay { [weak self] in self?.dismissFromOutsideOverlay() })
            }
            let panel = outsideClickOverlays[index]
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !panel.isVisible {
                panel.orderFrontRegardless()
                panel.displayIfNeeded()
            }
        }
    }

    func clearOutsideClickOverlays() {
        outsideClickOverlays.forEach { $0.close() }
        outsideClickOverlays.removeAll()
    }

    func dismissFromOutsideOverlay() {
        guard preferences.dismissMode == .outsideClick, outsideClickClosing == nil, !isSleeping, !isMissionControlActive else { return }
        let revealed = activeEntries.filter(\.revealed)
        let focused = frontmostWindow()?.window
        guard let entry = revealed.first(where: { entry in focused.map { CFEqual($0, entry.element) } ?? false })
            ?? revealed.first(where: { $0 === lastRevealed }) ?? revealed.last else { return }

        outsideClickClosing = entry
        perform { try hide(entry) }
        if outsideClickClosing === entry && !entry.isTransitioning {
            outsideClickClosing = nil
            updateOutsideClickOverlays()
        }
    }

    private func pointerNearVisibleIndicator(_ point: CGPoint) -> Bool {
        for entry in entries where visibleIndicatorIDs.contains(ObjectIdentifier(entry)) && entry.tab.isVisible {
            if entry.edge == .top {
                let frame = entry.tab.frame
                if frame.contains(point) || IndicatorButton.topHoverFrame(in: frame, thickness: preferences.indicatorWidth).contains(point) {
                    return true
                }
            } else if entry.tab.frame.contains(point) {
                return true
            }
        }
        return false
    }

    func requestPointerTick(after delay: Double = 0.02) {
        guard !isSleeping, !isMissionControlActive, !entries.isEmpty else { return }
        let clamped = max(0.005, delay)
        let deadline = ProcessInfo.processInfo.systemUptime + clamped
        if pointerWork != nil, let existing = pointerWorkDeadline, existing <= deadline + 0.005 { return }
        pointerWork?.cancel()
        pointerWorkDeadline = deadline
        let work = DispatchWorkItem { [weak self] in
            self?.pointerWork = nil
            self?.pointerWorkDeadline = nil
            self?.tick()
        }
        pointerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + clamped, execute: work)
    }

    func removeFocusObserver() {
        if let focusObserver { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(focusObserver), .commonModes) }
        focusObserver = nil; observedPID = nil
    }

    func configureFocusObserver() {
        guard !isSleeping, preferences.dismissMode == .escape, entries.contains(where: { $0.revealed }),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else { removeFocusObserver(); return }
        guard observedPID != pid else { return }
        removeFocusObserver()
        var observer: AXObserver?
        guard AXObserverCreate(pid, { _, element, _, context in
            guard let context else { return }
            let controller = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            AXUIElementSetMessagingTimeout(element, 0.1)
            if let focused = elementAttribute(element, kAXFocusedWindowAttribute),
               controller.activeEntries.contains(where: { $0.revealed && CFEqual($0.element, focused) }) { return }
            controller.schedulePinRaise()
        }, &observer) == .success, let observer else { return }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        guard AXObserverAddNotification(observer, application, kAXFocusedWindowChangedNotification as CFString,
            Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
        focusObserver = observer; observedPID = pid
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    var pinnedFocusTarget: StashedWindow? {
        guard !isSleeping, !isMissionControlActive, preferences.dismissMode == .escape else { return nil }
        let candidates = activeEntries.filter { $0.revealed && !$0.isTransitioning }
        return candidates.first(where: { $0 === lastRevealed }) ?? candidates.last
    }

    func schedulePinRaise() {
        guard !isSleeping, preferences.dismissMode == .escape, entries.contains(where: { $0.revealed }), raiseWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.raiseWork = nil
            guard !self.isSleeping, !self.isMissionControlActive, self.preferences.dismissMode == .escape,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            let pinned = self.activeEntries.filter { $0.revealed && !$0.isTransitioning }
            for entry in pinned.filter({ $0 !== self.lastRevealed }) + pinned.filter({ $0 === self.lastRevealed }) {
                let result = AXUIElementPerformAction(entry.element, kAXRaiseAction as CFString)
                if result != .success, result != .invalidUIElement {
                    let message = "\(entry.appName) refused to stay above other windows. Use Escape or Hide to return it to the stash."
                    if self.lastError != message { self.report(message, audible: false) }
                }
            }
            if let target = self.pinnedFocusTarget {
                let application = AXUIElementCreateApplication(target.recovery.pid)
                let focused = elementAttribute(application, kAXFocusedWindowAttribute)
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.recovery.pid
                    || focused.map({ !CFEqual($0, target.element) }) != false {
                    self.focusWindow(target)
                }
            }
        }
        raiseWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    func checkMissionControl() {
        guard !isSleeping, !entries.isEmpty,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [NSDictionary] else { return }
        let ownerKey = kCGWindowOwnerName as NSString
        let layerKey = kCGWindowLayer as NSString
        let nameKey = kCGWindowName as NSString
        let active: Bool
        if #available(macOS 27, *) {
            // WindowManager draws both a shield and a Spaces bar. The bar can outlast the shield during exit.
            var has14 = false
            var has19 = false
            for window in windows {
                guard (window[ownerKey] as? String) == "WindowManager",
                      let layer = (window[layerKey] as? NSNumber)?.intValue else { continue }
                if layer == 14 { has14 = true }
                else if layer == 19 { has19 = true }
                if has14 && (isMissionControlActive || has19) { break }
            }
            active = has14 && (isMissionControlActive || has19)
        } else {
            var found = false
            for window in windows {
                if (window[ownerKey] as? String) == "Dock",
                   (window[layerKey] as? NSNumber)?.intValue == 18,
                   window[nameKey] == nil {
                    found = true
                    break
                }
            }
            active = found
        }
        setMissionControlActive(active)
    }

    func setMissionControlActive(_ active: Bool) {
        guard isMissionControlActive != active else { return }
        isMissionControlActive = active
        let point = NSEvent.mouseLocation
        hoverIntent.cancel(blocking: CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16))
        layoutTabs()
    }

    @objc func systemWillSleep() {
        guard !isSleeping else { return }
        isSleeping = true; stopActivity(); hoverIntent.cancel()
        clearFocusBackdrops()
        displayRecoveryWork?.cancel(); displayRecoveryWork = nil
        dragCandidate = nil; draggedEntry = nil; dragEndedAt = nil
        for entry in entries {
            entry.previousFocus = nil
            entry.invalidWindowChecks = 0
            if entry.revealed || entry.isTransitioning {
                perform(audible: false) { try hide(entry, animated: false, returnFocus: false, preserveStash: true) }
            }
            entry.tab.orderOut(nil)
        }
    }

    @objc func systemDidWake() {
        // Screen and system wake notifications can arrive separately or without a matching sleep callback.
        isSleeping = false
        wakeRecoveryWork?.cancel(); wakeRecoveryWork = nil
        displayRecoveryWork?.cancel(); displayRecoveryWork = nil
        let point = NSEvent.mouseLocation
        hoverIntent.cancel(blocking: CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16))
        nextMaintenance = 0; nextGeometryCheck = 0; nextWorkAreaCheck = 0
        reconcileWake(attempt: 0)
    }

    func reconcileWake(attempt: Int) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isSleeping else { return }
            self.wakeRecoveryWork = nil
            if attempt == 0 { self.registerShortcuts() }
            if AXIsProcessTrusted(), self.escapeTap == nil { self.configureEscape() }
            for entry in self.entries {
                entry.invalidWindowChecks = 0
                if !entry.scope.marker.isVisible { entry.scope.marker.orderFrontRegardless() }
            }
            self.reconcileDisplays(restoreDisconnected: attempt == 2)
            // A missed sleep notification can leave a reveal in progress when the session resumes.
            for entry in self.activeEntries where entry.revealed || entry.isTransitioning {
                self.perform(audible: false) { try self.hide(entry, animated: false, returnFocus: false, preserveStash: true) }
            }
            self.reconcileStashes()
            self.updateActivity()
            if attempt < 2 && !self.entries.isEmpty { self.reconcileWake(attempt: attempt + 1) }
        }
        wakeRecoveryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.6 : 1.2), execute: work)
    }

    func applicationWillTerminate(_ notification: Notification) {
        clearFocusBackdrops()
        stopActivity()
    }
}
