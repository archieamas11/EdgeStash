import AppKit
import ApplicationServices
import EdgeStashCore

@main struct RuntimeChecks {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            precondition(applicationLaunchDate(finder) != nil, "Finder must remain stashable when AppKit omits its launch date")
            precondition(applicationLaunchDate(finder) == applicationLaunchDate(finder), "Finder process identity must remain stable for maintenance and restoration")
        }
        precondition(applicationLaunchDate(NSRunningApplication(processIdentifier: Int32.max)) == nil, "A missing process must never get a fabricated launch date")
        print("Passed Finder kernel-start identity and missing-process rejection checks.")
        struct CaptureFixture { let id: Int; let frame: CGRect; let title: String? }
        let captureFrame = CGRect(x: 500, y: -400, width: 300, height: 400)
        let fixtures = [CaptureFixture(id: 1, frame: captureFrame, title: "Capture title"),
                        CaptureFixture(id: 2, frame: captureFrame.offsetBy(dx: 600, dy: 0), title: "Other")]
        precondition(matchingCaptureWindow(fixtures, expectedFrame: captureFrame, title: "Accessibility title", frame: { $0.frame }, windowTitle: { $0.title })?.id == 1,
            "Notes-like differing AX/capture titles must not skip an unambiguous top slide")
        precondition(matchingCaptureWindow(fixtures, expectedFrame: captureFrame.offsetBy(dx: 100, dy: 0), title: "Capture title", frame: { $0.frame }, windowTitle: { $0.title })?.id == 1,
            "Stale corner bounds must allow a unique title within the same app")
        precondition(matchingCaptureWindow([fixtures[0], fixtures[0]], expectedFrame: captureFrame, title: "Capture title", frame: { $0.frame }, windowTitle: { $0.title }) == nil,
            "Ambiguous windows must never capture another document")
        precondition(matchingCaptureWindow(fixtures, windowNumber: 2, expectedFrame: captureFrame, title: "Accessibility title",
            windowID: { CGWindowID($0.id) }, frame: \.frame, windowTitle: \.title)?.id == 2,
            "An exact window ID must survive stale bounds and mismatched titles after a focus change")
        let controller = AppDelegate()
        controller.preferences.stackByApp = false
        controller.preferences.animate = false
        controller.preferences.indicatorDragModifier = "option"
        let screen = NSScreen.main!.frame
        let scope = StashScope(screen: screen)
        let deadline = Date().addingTimeInterval(1)
        while !scope.isActive && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let record = Recovery(pid: ProcessInfo.processInfo.processIdentifier, launched: applicationLaunchDate(NSRunningApplication.current)!, title: "Disposable", original: CGRect(x: 100, y: 100, width: 400, height: 300))
        controller.entries = (0..<2).map { _ in
            let panel = TabPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.contentView = IndicatorButton(title: "", target: nil, action: nil)
            return StashedWindow(element: AXUIElementCreateApplication(record.pid), recovery: record, edge: .left,
                screen: flip(screen, primaryHeight: controller.primaryHeight), tab: panel, scope: scope)
        }
        precondition(controller.anchorKey(for: controller.entries[0]) != controller.anchorKey(for: controller.entries[1]),
            "Unstacked windows from one app need independent movement anchors")
        controller.layoutTabs()
        precondition(controller.pollingInterval == 0.5, "Hidden stashes must use the slower maintenance timer")
        precondition((controller.entries[0].tab.contentView as? IndicatorButton)?.moveModifiers == .option, "Selected drag modifier must reach native indicators")
        let firstEntry = controller.entries[0]
        let secondEntry = controller.entries[1]
        controller.preferences.animate = true
        precondition(controller.missionControlTimer == nil, "Idle state outside Mission Control must not run a separate Mission Control polling timer")
        controller.setMissionControlActive(true)
        precondition(controller.missionControlTimer != nil, "Active Mission Control must poll promptly to detect exit")
        controller.layoutTabs()
        precondition(controller.entries.allSatisfy { !$0.tab.isVisible && $0.indicatorEntrancePending },
            "Mission Control must keep indicators hidden across layout passes and preserve their return animations")
        controller.setMissionControlActive(false)
        precondition(controller.missionControlTimer == nil, "Leaving Mission Control must stop its dedicated timer")
        precondition(controller.entries.allSatisfy { $0.tab.isVisible && !$0.indicatorEntrancePending },
            "Leaving Mission Control must present each eligible indicator once")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(controller.entries.allSatisfy { $0.tab.isSliding },
                "Returning indicators must slide in when animations are enabled")
        }
        controller.preferences.animate = false
        controller.layoutTabs()
        secondEntry.element = AXUIElementCreateSystemWide()
        firstEntry.previousFocus = WindowFocus(application: .current, window: nil)
        secondEntry.previousFocus = WindowFocus(application: .current, window: firstEntry.element)
        controller.finishHiding(firstEntry, returnFocus: false)
        precondition(firstEntry.previousFocus == nil && secondEntry.previousFocus?.application == .current
                     && secondEntry.previousFocus?.window == nil,
            "Hiding the first of two revealed stashes must transfer its focus return target")
        secondEntry.previousFocus = nil
        let remainingFrame = secondEntry.tab.frame
        controller.entries[0].revealed = true
        controller.layoutTabs()
        precondition(controller.entries[1].tab.frame == remainingFrame, "Opening a peer must not shift a hover target under the pointer")
        precondition(controller.pollingInterval == 0.12, "Revealed stashes must track geometry with a bounded cadence")
        let backdropWindows = (0..<2).map { index in
            let frame = CGRect(x: screen.midX - 180 + CGFloat(index * 190), y: screen.midY - 60, width: 160, height: 120)
            let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.backgroundColor = .systemBlue
            window.isReleasedWhenClosed = false
            window.orderFrontRegardless()
            return window
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let backdropDisplay = displayID(NSScreen.main!)!
        firstEntry.windowNumber = CGWindowID(backdropWindows[0].windowNumber)
        secondEntry.windowNumber = CGWindowID(backdropWindows[1].windowNumber)
        secondEntry.revealed = true
        controller.updateFocusBackdrops()
        precondition(controller.focusBackdrops.isEmpty, "Existing users must have no backdrop until they enable one")
        controller.preferences.dimBackground = true
        controller.updateFocusBackdrops()
        guard let backdrop = controller.focusBackdrops[backdropDisplay] else {
            preconditionFailure("A revealed window with black opacity must show a backdrop on its display")
        }
        precondition(backdrop.isVisible && backdrop.ignoresMouseEvents && !backdrop.canBecomeKey,
            "The backdrop must not intercept outside clicks or take keyboard focus")
        precondition(backdrop.frame == NSScreen.main!.visibleFrame, "The background effect must stay inside the stash display's usable area")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let windowOrder = windowServerWindows(options: .optionOnScreenOnly)!.map(\.id)
        let backdropIndex = windowOrder.firstIndex(of: CGWindowID(backdrop.windowNumber))!
        precondition(backdropWindows.allSatisfy { windowOrder.firstIndex(of: CGWindowID($0.windowNumber))! < backdropIndex },
            "Multiple revealed stashes must stay above the backdrop")
        controller.preferences.backgroundOpacity = 0
        controller.updateFocusBackdrops()
        precondition(controller.focusBackdrops.isEmpty && !backdrop.isVisible, "Zero opacity must release the overlay")
        controller.preferences.blurBackground = true
        controller.updateFocusBackdrops()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            precondition(controller.focusBackdrops[backdropDisplay]?.isVisible == true, "Blur must work with dimming at zero")
        }
        firstEntry.revealed = false
        secondEntry.revealed = false
        controller.updateFocusBackdrops()
        precondition(controller.focusBackdrops.isEmpty, "Hiding the last stash must release the backdrop")
        controller.preferences.animate = true
        controller.preferences.animationDuration = 0.18
        controller.preferences.backgroundOpacity = 45
        firstEntry.revealed = true
        controller.updateFocusBackdrops()
        let fadingBackdrop = controller.focusBackdrops[backdropDisplay]!
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            precondition(fadingBackdrop.alphaValue < 1, "A new backdrop must fade in from transparent")
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            precondition(fadingBackdrop.alphaValue == 1, "The backdrop must reach full configured intensity")
            firstEntry.revealed = false
            firstEntry.holdsBackdropForCapture = true
            controller.updateFocusBackdrops()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            precondition(fadingBackdrop.alphaValue == 1, "The backdrop must hold while a closing capture is pending")
            firstEntry.holdsBackdropForCapture = false
            controller.updateFocusBackdrops()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            precondition(fadingBackdrop.isVisible && fadingBackdrop.alphaValue > 0 && fadingBackdrop.alphaValue < 1,
                "A closing backdrop must gradually fade while it is still ordered")
            backdropWindows[1].orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            controller.updateFocusBackdrops()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            let order = windowServerWindows(options: .optionOnScreenOnly)!.map(\.id)
            precondition(order.firstIndex(of: CGWindowID(fadingBackdrop.windowNumber))! <
                order.firstIndex(of: CGWindowID(backdropWindows[1].windowNumber))!,
                "After the last stash hides, a foreground window must not cover the fading backdrop")
            controller.stopActivity()
            precondition(fadingBackdrop.isVisible, "Stopping idle polling must not cut off the fade")
            firstEntry.revealed = true
            controller.updateFocusBackdrops()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            precondition(controller.focusBackdrops[backdropDisplay] === fadingBackdrop && fadingBackdrop.alphaValue == 1,
                "Reopening must reverse the fade without releasing the backdrop")
            firstEntry.revealed = false
            controller.updateFocusBackdrops()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            precondition(controller.focusBackdrops.isEmpty && !fadingBackdrop.isVisible,
                "The last backdrop must close after its fade finishes")
        }
        firstEntry.revealed = false
        controller.preferences.animate = false
        controller.preferences.blurBackground = false
        controller.preferences.dimBackground = false
        firstEntry.windowNumber = nil
        secondEntry.windowNumber = nil
        controller.updateFocusBackdrops()
        backdropWindows.forEach { $0.close() }
        print("Passed backdrop opt-in, ordering, click-through, independent effects, and teardown checks.")
        let beforeSwap = controller.entries.map { $0.tab.frame }
        controller.dragIndicator(controller.entries[0], center: CGPoint(x: beforeSwap[1].midX, y: beforeSwap[1].midY), finished: true)
        precondition(controller.entries[0].tab.frame == beforeSwap[1] && controller.entries[1].tab.frame == beforeSwap[0], "Full-edge dragging must swap reserved slots")
        controller.preferences.fullEdgeIndicators = false
        controller.preferences.indicatorGap = 40
        controller.preferences.indicatorAnchors[controller.anchorKey(for: controller.entries[0])] = 0.2
        controller.preferences.indicatorAnchors[controller.anchorKey(for: controller.entries[1])] = 0.6
        controller.layoutTabs()
        let first = controller.entries[0]
        let visibleScreen = flip(controller.visibleScreen(for: first), primaryHeight: controller.primaryHeight)
        let proposed = CGPoint(x: visibleScreen.midX, y: visibleScreen.minY + visibleScreen.height * 0.73)
        let savedPreference = UserDefaults.standard.object(forKey: controller.preferencesKey)
        defer {
            if let savedPreference { UserDefaults.standard.set(savedPreference, forKey: controller.preferencesKey) }
            else { UserDefaults.standard.removeObject(forKey: controller.preferencesKey) }
        }
        controller.dragIndicator(first, center: proposed, finished: false)
        precondition(abs(first.tab.frame.midY - proposed.y) <= 10 && first.tab.frame.minX == visibleScreen.minX,
            "Dragging an indicator must provide live visual movement along its edge before release")
        controller.dragIndicator(first, center: proposed, finished: true)
        precondition(first.edge == .left && first.tab.frame.minX == visibleScreen.minX,
            "Repositioning must stay on its stashed edge despite horizontal pointer movement")
        precondition(abs(first.tab.frame.midY - proposed.y) <= 1,
            "A manually moved note must retain the requested vertical position")
        precondition(!controller.entries[1].tab.frame.intersects(first.tab.frame), "Custom movement must never overlap its neighbor")
        let pointer = CGPoint(x: first.tab.frame.midX, y: first.tab.frame.midY)
        let targets = [(id: ObjectIdentifier(first), frame: first.tab.frame)]
        precondition(controller.hoverIntent.target(pointer: pointer, targets: targets, now: 0, delay: 0, transitioning: false, mouseDown: false) == nil,
            "Releasing a moved note must not immediately open its stash")
        _ = controller.hoverIntent.target(pointer: CGPoint(x: visibleScreen.midX, y: visibleScreen.maxY), targets: targets, now: 1, delay: 0, transitioning: false, mouseDown: false)
        precondition(controller.hoverIntent.target(pointer: pointer, targets: targets, now: 2, delay: 0, transitioning: false, mouseDown: false) == ObjectIdentifier(first),
            "Hover-to-open must resume after leaving and re-entering a moved note")
        let aligned = controller.presentationFrame(for: first)
        let note = flip(first.noteFrame!, primaryHeight: controller.primaryHeight)
        let usable = controller.visibleScreen(for: first)
        let expectedY = min(max(note.midY - aligned.height / 2, usable.minY), usable.maxY - aligned.height)
        precondition(abs(aligned.minY - expectedY) <= 1,
            "Revealed windows must follow a moved indicator while remaining inside usable screen bounds")
        for edge in [Edge.top, .bottom] {
            first.edge = edge
            if edge == .bottom && !AXIsProcessTrusted() {
                // Untrusted check executables use a Dock footprint fixture; the installed app reads real Accessibility items.
                controller.dockFrames = [CGRect(x: first.screen.minX + first.screen.width * 0.2, y: first.screen.maxY - 80, width: first.screen.width * 0.6, height: 80)]
                controller.probesDock = true
                controller.nextWorkAreaCheck = ProcessInfo.processInfo.systemUptime + 5
            }
            if edge == .bottom {
                precondition(controller.indicatorScreen(for: first) == first.screen,
                    "Bottom notes must use the physical bottom edge so they can sit beside the Dock")
            }
            controller.layoutTabs()
            let frame = flip(first.noteFrame!, primaryHeight: controller.primaryHeight)
            if edge == .top, let cutout = controller.topCutout(for: first) {
                precondition(!frame.intersects(cutout) && frame.minY == first.screen.minY, "Top notes must sit beside the camera cutout at the physical edge")
                controller.entries[1].edge = .top
                controller.layoutTabs()
                let proposed = flip(CGRect(origin: CGPoint(x: cutout.midX, y: cutout.minY), size: .zero), primaryHeight: controller.primaryHeight).origin
                controller.dragIndicator(first, center: proposed, finished: true)
                let savedFrame = first.tab.frame
                let safe = flip(savedFrame, primaryHeight: controller.primaryHeight)
                precondition(!safe.intersects(cutout) && safe.minY == first.screen.minY, "Dragging across the notch must stay on a safe side")
                controller.layoutTabs()
                precondition(first.tab.frame == savedFrame, "Saved anchors must retain their actual safe position after layout")
                precondition(!controller.entries[1].tab.frame.intersects(first.tab.frame), "Top movement must preserve collision-free placement")
                controller.entries[1].edge = .left
            } else {
                precondition(abs((edge == .top ? frame.minY : frame.maxY) - (edge == .top ? first.screen.minY : first.screen.maxY)) <= 1,
                    "Top and bottom notes must stay at their physical screen edges")
            }
            if edge == .bottom, controller.visibleScreen(for: first).maxY < first.screen.maxY - 8 {
                precondition(controller.indicatorObstruction(for: first) != nil, "A bottom Dock footprint must provide bounds for side placement")
            }
            if edge == .bottom, let dock = controller.indicatorObstruction(for: first) {
                precondition(!frame.intersects(dock), "Bottom notes must be beside the Dock footprint")
                let proposed = flip(CGRect(origin: CGPoint(x: dock.midX, y: first.screen.maxY), size: .zero), primaryHeight: controller.primaryHeight).origin
                controller.dragIndicator(first, center: proposed, finished: true)
                let dragged = flip(first.tab.frame, primaryHeight: controller.primaryHeight)
                precondition(dragged.maxY == first.screen.maxY && !dragged.intersects(dock), "Dragging across the Dock must clamp sideways, never above it")
            }
            let systemLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(edge == .top ? .mainMenuWindow : .dockWindow)))
            precondition(first.tab.level < systemLevel && first.tab.level > .floating,
                "System controls must receive clicks first, while stash indicators stay above outside-click overlays")

            // Exercise WindowServer routing with overlapping windows at the production levels.
            let probeFrame = CGRect(x: screen.midX - 30, y: screen.midY - 15, width: 60, height: 30)
            let systemControl = NSPanel(contentRect: probeFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            systemControl.level = systemLevel
            let tab = TabPanel(contentRect: probeFrame.offsetBy(dx: 30, dy: 0), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            tab.setIndicatorEdge(edge)
            systemControl.orderFrontRegardless()
            tab.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let overlap = CGPoint(x: probeFrame.maxX - 10, y: probeFrame.midY)
            let exposedTab = CGPoint(x: probeFrame.maxX + 10, y: probeFrame.midY)
            precondition(NSWindow.windowNumber(at: overlap, belowWindowWithWindowNumber: 0) == systemControl.windowNumber,
                "A click shared with the indicator must go to the system control")
            precondition(NSWindow.windowNumber(at: exposedTab, belowWindowWithWindowNumber: 0) == tab.windowNumber,
                "An exposed indicator must still receive clicks")
            tab.close()
            systemControl.close()
            let shown = controller.presentationFrame(for: first)
            precondition(controller.visibleScreen(for: first).contains(shown), "Real app windows must still fit within usable bounds")
        }
        let menuLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)))
        let dockLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        let probeIcon = NSImage(size: CGSize(width: 32, height: 32))
        probeIcon.lockFocus(); NSColor.systemBlue.setFill(); NSRect(x: 0, y: 0, width: 32, height: 32).fill(); probeIcon.unlockFocus()
        for edge in Edge.allCases {
            first.edge = edge
            controller.layoutTabs()
            precondition(first.tab.level < menuLevel && first.tab.level < dockLevel && first.tab.level > .floating,
                "Indicators on all four edges must sit below system menu bar and Dock while staying above outside-click overlays")

            for systemLevel in [menuLevel, dockLevel] {
                let probeFrame = CGRect(x: screen.midX - 30, y: screen.midY - 15, width: 60, height: 30)
                let systemControl = NSPanel(contentRect: probeFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                systemControl.level = systemLevel
                let tab = TabPanel(contentRect: probeFrame.offsetBy(dx: 30, dy: 0), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                tab.setIndicatorEdge(edge)
                systemControl.orderFrontRegardless()
                tab.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                let overlap = CGPoint(x: probeFrame.maxX - 10, y: probeFrame.midY)
                let exposedTab = CGPoint(x: probeFrame.maxX + 10, y: probeFrame.midY)
                precondition(NSWindow.windowNumber(at: overlap, belowWindowWithWindowNumber: 0) == systemControl.windowNumber,
                    "A click shared with the indicator must go to the system control on all edges")
                precondition(tab.ownsWindowNumber(NSWindow.windowNumber(at: exposedTab, belowWindowWithWindowNumber: 0)),
                    "An exposed indicator must still receive clicks on all edges")
                tab.close()
                systemControl.close()
            }

            let bgFrame = CGRect(x: screen.midX - 150, y: screen.midY - 150, width: 300, height: 300)
            let bgWindow = NSPanel(contentRect: bgFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            bgWindow.isReleasedWhenClosed = false
            bgWindow.orderFrontRegardless()
            let tabFrame: CGRect
            switch edge {
            case .left: tabFrame = CGRect(x: bgFrame.minX, y: bgFrame.minY, width: 44, height: 240)
            case .right: tabFrame = CGRect(x: bgFrame.maxX - 44, y: bgFrame.minY, width: 44, height: 240)
            case .top: tabFrame = CGRect(x: bgFrame.minX, y: bgFrame.maxY - 44, width: 240, height: 44)
            case .bottom: tabFrame = CGRect(x: bgFrame.minX, y: bgFrame.minY, width: 240, height: 44)
            }
            let hitTab = TabPanel(contentRect: tabFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            let hitButton = IndicatorButton(title: "", target: nil, action: nil)
            hitButton.edge = edge
            hitButton.thickness = 4
            hitButton.showIcon = true
            hitButton.iconSize = 32
            hitButton.icon = probeIcon
            hitTab.contentView = hitButton
            hitTab.setIndicatorEdge(edge)
            hitTab.place(at: tabFrame)
            hitTab.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            let barPoint: CGPoint
            let transparentPoint: CGPoint
            switch edge {
            case .left:
                barPoint = CGPoint(x: tabFrame.minX + 2, y: tabFrame.minY + 12)
                transparentPoint = CGPoint(x: tabFrame.maxX - 8, y: tabFrame.minY + 12)
            case .right:
                barPoint = CGPoint(x: tabFrame.maxX - 2, y: tabFrame.minY + 12)
                transparentPoint = CGPoint(x: tabFrame.minX + 8, y: tabFrame.minY + 12)
            case .top:
                barPoint = CGPoint(x: tabFrame.minX + 12, y: tabFrame.maxY - 2)
                transparentPoint = CGPoint(x: tabFrame.minX + 12, y: tabFrame.minY + 8)
            case .bottom:
                barPoint = CGPoint(x: tabFrame.minX + 12, y: tabFrame.minY + 2)
                transparentPoint = CGPoint(x: tabFrame.minX + 12, y: tabFrame.maxY - 8)
            }
            let iconScreenRect = hitTab.convertToScreen(hitButton.convert(hitButton.iconHitFrame, to: nil))
            let iconPoint = CGPoint(x: iconScreenRect.midX, y: iconScreenRect.midY)

            precondition(hitTab.ownsWindowNumber(NSWindow.windowNumber(at: barPoint, belowWindowWithWindowNumber: 0)),
                "The visible bar must receive clicks on all four edges")
            precondition(hitTab.ownsWindowNumber(NSWindow.windowNumber(at: iconPoint, belowWindowWithWindowNumber: 0)),
                "The visible icon must receive clicks on all four edges")
            precondition(NSWindow.windowNumber(at: transparentPoint, belowWindowWithWindowNumber: 0) == bgWindow.windowNumber,
                "Transparent padding inside an indicator panel must pass clicks through on all four edges")

            hitButton.thickness = 0
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            precondition(hitTab.ownsWindowNumber(NSWindow.windowNumber(at: iconPoint, belowWindowWithWindowNumber: 0)),
                "Zero-thickness mode must keep the floating icon clickable")
            precondition(NSWindow.windowNumber(at: barPoint, belowWindowWithWindowNumber: 0) == bgWindow.windowNumber,
                "Zero-thickness mode with an icon must pass edge clicks away from the icon through")

            hitButton.thickness = 4
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            hitTab.slideOut(to: tabFrame.offsetBy(dx: -40, dy: 0), duration: 0.2)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            precondition(NSWindow.windowNumber(at: iconPoint, belowWindowWithWindowNumber: 0) == bgWindow.windowNumber
                && NSWindow.windowNumber(at: barPoint, belowWindowWithWindowNumber: 0) == bgWindow.windowNumber,
                "An exiting indicator must immediately pass clicks through on both bar and icon")

            hitTab.close()
            bgWindow.close()
        }
        first.edge = .left
        controller.layoutTabs()
        controller.stopActivity(); controller.entries.forEach { $0.tab.close() }; scope.marker.close()
        controller.entries = []; controller.updateActivity()
        precondition(controller.timer == nil && controller.globalMouseMonitor == nil && controller.localMouseMonitor == nil,
            "No-stash idle must remove timers and mouse monitors")
        let motionPanel = TabPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        for edge in Edge.allCases {
            let display = controller.screens[0]
            let target = edge.tabFrame(screen: display, index: 0, count: 1)
            let cocoaTarget = flip(target, primaryHeight: controller.primaryHeight)
            let origin = flip(edge.hiddenFrame(target, screen: display, sliver: 0), primaryHeight: controller.primaryHeight)
            motionPanel.present(at: cocoaTarget, from: origin, duration: 0.04)
            precondition(motionPanel.isSliding && framesMatch(motionPanel.frame, origin, tolerance: 1),
                "A return slide must start outside the screen without AppKit clamping it")
            motionPanel.place(at: cocoaTarget)
            precondition(motionPanel.isSliding, "Layout must not interrupt an in-progress return to the same slot")
            let deadline = Date().addingTimeInterval(0.5)
            while motionPanel.isSliding && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(!motionPanel.isSliding && framesMatch(motionPanel.frame, cocoaTarget, tolerance: 1),
                "A native note slide must finish at its exact reserved slot on all four edges")
            motionPanel.slideOut(to: origin, duration: 0.08)
            precondition(motionPanel.isExiting && motionPanel.ignoresMouseEvents,
                "An exiting indicator must slide without intercepting clicks")
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            precondition(motionPanel.isExiting && motionPanel.frame != cocoaTarget,
                "The indicator must move toward the edge before hiding")
            let exitDeadline = Date().addingTimeInterval(0.5)
            while motionPanel.isSliding && Date() < exitDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(!motionPanel.isVisible && !motionPanel.ignoresMouseEvents && framesMatch(motionPanel.frame, origin, tolerance: 1),
                "The indicator must finish outside its edge and reset input handling")
        }
        motionPanel.present(at: CGRect(x: 0, y: 0, width: 30, height: 48), from: CGRect(x: -30, y: 0, width: 30, height: 48), duration: 1)
        motionPanel.cancelSlide()
        precondition(!motionPanel.isSliding && motionPanel.isVisible, "Starting a drag must cancel the return slide without hiding the indicator")
        let relocated = CGRect(x: 0, y: 120, width: 30, height: 96)
        motionPanel.place(at: relocated, animated: true, duration: 0.05)
        precondition(motionPanel.isSliding, "Relocating a visible indicator with motion enabled must animate smoothly")
        let relocateDeadline = Date().addingTimeInterval(0.5)
        while motionPanel.isSliding && Date() < relocateDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(!motionPanel.isSliding && framesMatch(motionPanel.frame, relocated, tolerance: 1),
            "Animated slot relocation must interpolate both position and size to the exact target")
        motionPanel.present(at: CGRect(x: 0, y: 0, width: 30, height: 48), from: CGRect(x: -30, y: 0, width: 30, height: 48), duration: 1)
        motionPanel.orderOut(nil)
        precondition(!motionPanel.isSliding && !motionPanel.isVisible, "Hidden indicators must cancel their return timers")
        motionPanel.close()
        let image = NSImage(size: CGSize(width: 32, height: 32))
        image.lockFocus(); NSColor.systemGreen.setFill(); NSRect(x: 0, y: 0, width: 32, height: 32).fill(); image.unlockFocus()
        let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let imageSlide = WindowImageSlide()
        let shown = CGRect(x: controller.screens[0].midX - 150, y: controller.screens[0].minY + 26, width: 300, height: 240)
        let hidden = Edge.top.hiddenFrame(shown, screen: controller.screens[0], sliver: 0)
        var prepared = false
        var completions = 0
        var finalImageFrame = CGRect.zero
        imageSlide.start(from: hidden, to: shown, screen: controller.screens[0], primaryHeight: controller.primaryHeight, duration: 0.12,
            capture: { pixels }, isValid: { true }, prepare: {
                precondition(imageSlide.imageLayer!.frame.maxY > imageSlide.panel!.frame.height,
                    "A clamped top window must start above its destination")
                prepared = true
            }, completion: { completed in
                precondition(completed && prepared, "The real-window handoff must occur after preparing and completing the image slide")
                finalImageFrame = imageSlide.imageLayer!.frame
                completions += 1
            })
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(prepared && completions == 0 && imageSlide.panel?.ignoresMouseEvents == true,
            "The top stand-in must animate without intercepting clicks")
        precondition(imageSlide.panel!.contentView!.layer!.masksToBounds, "The stand-in must clip image content at the display boundary")
        precondition(imageSlide.panel!.frame.intersection(NSScreen.screens[0].frame) == imageSlide.panel!.frame,
            "The image viewport must stay on its originating display")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        precondition(completions == 1 && finalImageFrame.origin == .zero, "The image must finish aligned with the real window")
        precondition(imageSlide.panel == nil && imageSlide.imageLayer == nil, "A completed slide must discard the window image and panel")
        let display = controller.screens[0]
        firstEntry.edge = .right
        firstEntry.noteFrame = flip(Edge.right.tabFrame(screen: display, index: 0, count: 1), primaryHeight: controller.primaryHeight)
        let compact = controller.compactImageFrame(for: firstEntry, window: shown)!
        let closing = controller.compactImageFrame(for: firstEntry, window: shown, closing: true)!
        precondition(closing.minX == display.maxX && closing.midY == compact.midY && closing.size == compact.size,
            "Compact closing must clear the display along the indicator's edge before the return slide")
        controller.preferences.fullEdgeIndicators = true
        let fullBar = Edge.right.packedTabFrames(screen: display, count: 1, length: 48, width: 24, gap: 0, fullEdge: true)[0]
        firstEntry.noteFrame = flip(fullBar, primaryHeight: controller.primaryHeight)
        guard let fullAnchor = controller.compactImageFrame(for: firstEntry, window: shown),
              let fullExit = controller.compactImageFrame(for: firstEntry, window: shown, closing: true) else {
            preconditionFailure("Full-edge indicators must support the default expand and shrink animation")
        }
        precondition(fullBar.contains(fullAnchor) && fullAnchor.midY == fullBar.midY && fullAnchor.height <= 48,
            "A full-edge indicator must expand from a compact point centered in its reserved slot")
        precondition(fullExit.minX == display.maxX && fullExit.midY == fullAnchor.midY && fullExit.size == fullAnchor.size,
            "A full-edge window must shrink beyond the same indicator before it returns")
        for edge in Edge.allCases {
            firstEntry.edge = edge
            let bar = edge.packedTabFrames(screen: display, count: 2, length: 48, width: 24, gap: 8, fullEdge: true)[1]
            firstEntry.noteFrame = flip(bar, primaryHeight: controller.primaryHeight)
            let anchor = controller.compactImageFrame(for: firstEntry, window: shown)!
            let exit = controller.compactImageFrame(for: firstEntry, window: shown, closing: true)!
            precondition(abs(anchor.midX - bar.midX) < 0.001 && abs(anchor.midY - bar.midY) < 0.001 &&
                anchor.width <= 48 && anchor.height <= 48 && exit.intersection(display).isEmpty,
                "Expand and shrink must follow the correct full-edge slot on every edge")
            controller.preferences.windowAnimation = .slide
            precondition(controller.compactImageFrame(for: firstEntry, window: shown) == nil &&
                controller.compactImageFrame(for: firstEntry, window: shown, closing: true) == nil,
                "Slide must use straight motion instead of an indicator anchor")
            controller.preferences.windowAnimation = .expand
        }
        controller.preferences.fullEdgeIndicators = false
        for (origin, destination) in [(compact, shown), (shown, closing), (fullAnchor, shown), (shown, fullExit)] {
            var finished = false
            imageSlide.start(from: origin, to: destination, screen: display, primaryHeight: controller.primaryHeight, duration: 0.06, closing: origin == shown,
                capture: { pixels }, isValid: { true }, prepare: {
                    let initial = imageSlide.panel!.convertToScreen(imageSlide.imageLayer!.frame)
                    precondition(framesMatch(initial, flip(origin, primaryHeight: controller.primaryHeight), tolerance: 1),
                        "Compact motion must start at the indicator or the revealed window")
                }, completion: { completed in
                    let final = imageSlide.panel!.convertToScreen(imageSlide.imageLayer!.frame)
                    precondition(completed && framesMatch(final, flip(destination, primaryHeight: controller.primaryHeight), tolerance: 1),
                        "Compact motion must finish at the revealed window or beyond the indicator edge")
                    finished = true
                })
            let deadline = Date().addingTimeInterval(0.5)
            while !finished && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(finished && imageSlide.panel == nil, "Compact motion must finish and discard its stand-in")
        }
        var lateImage: CheckedContinuation<CGImage?, Never>?
        imageSlide.start(from: shown, to: hidden, screen: controller.screens[0], primaryHeight: controller.primaryHeight, duration: 0.04,
            capture: { await withCheckedContinuation { lateImage = $0 } }, isValid: { true }, prepare: {}, completion: { _ in preconditionFailure("Cancelled captures must never reopen a window") })
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        imageSlide.cancel(); lateImage!.resume(returning: pixels)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(imageSlide.panel == nil, "An image arriving after cancellation must be discarded")
        var interrupted = false
        imageSlide.start(from: shown, to: hidden, screen: controller.screens[0], primaryHeight: controller.primaryHeight, duration: 0.2,
            capture: { pixels }, isValid: { true }, prepare: {}, completion: { interrupted = !$0 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        imageSlide.finishImmediately()
        precondition(interrupted && imageSlide.panel == nil, "Turning off motion must hand control back immediately")
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        var failedCapture = false
        imageSlide.start(from: hidden, to: shown, screen: controller.screens[0], primaryHeight: controller.primaryHeight, duration: 0.04,
            capture: { nil }, isValid: { true }, prepare: { preconditionFailure("An unavailable image must not conceal the real window") }, completion: { failedCapture = !$0 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        precondition(failedCapture && imageSlide.panel == nil, "Capture failure must return control to the ordinary reveal path")
        var captureTimeout = false
        var stalledCapture: CheckedContinuation<CGImage?, Never>?
        imageSlide.start(from: hidden, to: shown, screen: controller.screens[0], primaryHeight: controller.primaryHeight, duration: 0.04,
            capture: { await withCheckedContinuation { stalledCapture = $0 } }, isValid: { true }, prepare: { preconditionFailure("A timed-out image must not conceal a window") }, completion: { captureTimeout = !$0 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        precondition(captureTimeout && imageSlide.panel == nil, "A stalled capture must fall back without blocking window recovery")
        stalledCapture!.resume(returning: pixels)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(imageSlide.panel == nil, "A late timed-out capture must not display a panel")
        var failedPrepare = false
        imageSlide.start(from: shown, to: hidden, screen: controller.screens[0], primaryHeight: controller.primaryHeight, duration: 0.04,
            capture: { pixels }, isValid: { true }, prepare: { throw StashError.message("fixture") }, completion: { failedPrepare = !$0 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        precondition(failedPrepare && imageSlide.panel == nil, "A refused real-window move must discard the stand-in")
        print("Passed clipped top-edge slides, compact expansion and collapse, real-window handoff, cleanup, cancellation, Space/sleep interruption, and capture-failure fallback checks.")
        let wakeScope = StashScope(screen: screen)
        let wakeTab = TabPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        wakeTab.contentView = IndicatorButton(title: "", target: nil, action: nil)
        let wakeEntry = StashedWindow(element: AXUIElementCreateApplication(record.pid), recovery: record, edge: .left,
            screen: flip(screen, primaryHeight: controller.primaryHeight), tab: wakeTab, scope: wakeScope)
        controller.entries = [wakeEntry]; controller.layoutTabs()
        wakeScope.marker.orderOut(nil); wakeTab.orderOut(nil)
        controller.systemDidWake()
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        precondition(wakeScope.marker.isVisible && wakeTab.isVisible,
            "A repeated or late wake notification must repair missing markers and indicators even when already awake")
        let wakeDeadline = Date().addingTimeInterval(5)
        while controller.wakeRecoveryWork != nil && Date() < wakeDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        precondition(controller.wakeRecoveryWork == nil, "Wake recovery must finish all settling passes")
        wakeEntry.screen = wakeEntry.screen.offsetBy(dx: 60, dy: 0)
        controller.reconcileDisplays(restoreDisconnected: true)
        precondition(controller.entries.first === wakeEntry && controller.screens.contains(wakeEntry.screen),
            "Coordinate changes on the same display must preserve the stash")
        controller.preferences.dismissMode = .pointerLeaves
        wakeEntry.revealed = true; wakeTab.orderOut(nil)
        let clickFrame = flip(wakeEntry.geometry.displayedFrame, primaryHeight: controller.primaryHeight)
        precondition(wakeTab.hasShadow, "Indicators must have a native shadow")
        precondition(controller.outsideClickTargets(at: CGPoint(x: clickFrame.midX, y: clickFrame.midY)).isEmpty,
            "Clicks inside a revealed window must keep it open")
        let outsideClick = CGPoint(x: clickFrame.maxX + 50, y: clickFrame.maxY + 50)
        precondition(controller.outsideClickTargets(at: outsideClick).first === wakeEntry,
            "An outside click must dismiss immediately in cursor mode")
        controller.preferences.waitForStationaryCursor = true
        precondition(controller.outsideClickTargets(at: outsideClick).isEmpty,
            "Stationary cursor mode must wait instead of reacting to outside clicks")
        controller.preferences.dismissMode = .outsideClick
        controller.preferences.openOnHover = false
        controller.tick()
        precondition(wakeEntry.revealed, "Pointer movement and the hide delay must have no effect in outside-click mode")
        precondition(controller.outsideClickTargets(at: outsideClick).isEmpty,
            "Outside-click mode must use the overlay instead of observing delivered clicks")
        let inside = CGPoint(x: clickFrame.midX, y: clickFrame.midY)
        precondition(controller.outsideClickOverlays.allSatisfy { !$0.frame.contains(inside) },
            "The overlay must leave the revealed window interactive")
        guard let overlay = controller.outsideClickOverlays.first(where: { $0.frame.contains(outsideClick) }) else {
            preconditionFailure("The overlay must cover the desktop outside the revealed window")
        }
        precondition(!overlay.canBecomeKey && !overlay.canBecomeMain,
            "An outside-click overlay must never take keyboard focus")
        wakeTab.setFrame(CGRect(x: outsideClick.x - 5, y: outsideClick.y - 5, width: 10, height: 10), display: true)
        wakeTab.orderFrontRegardless()
        precondition(wakeTab.level.rawValue > overlay.level.rawValue, "Indicators must remain clickable above the overlay")
        wakeTab.orderOut(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(NSWindow.windowNumber(at: outsideClick, belowWindowWithWindowNumber: 0) == overlay.windowNumber,
            "WindowServer must route an outside click to the invisible overlay")
        var outsidePresses = 0
        let inputOverlay = OutsideClickOverlay { outsidePresses += 1 }
        inputOverlay.setFrame(CGRect(x: outsideClick.x, y: outsideClick.y, width: 20, height: 20), display: true)
        inputOverlay.orderFrontRegardless()
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp] {
            inputOverlay.sendEvent(NSEvent.mouseEvent(with: type, location: CGPoint(x: 10, y: 10), modifierFlags: [],
                timestamp: 0, windowNumber: inputOverlay.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        precondition(outsidePresses == 2 && !inputOverlay.isKeyWindow,
            "Outside clicks must fire once per release without activating the overlay")
        inputOverlay.close()
        controller.preferences.dismissMode = .escape
        controller.updateOutsideClickOverlays()
        precondition(controller.outsideClickOverlays.isEmpty, "Leaving outside-click mode must remove its input overlays")
        print("Passed transparent outside-click routing, nonactivating click handling, indicator access, and overlay teardown checks.")
        precondition(controller.outsideClickTargets(at: outsideClick).isEmpty,
            "Outside-click dismissal must not change Escape mode")
        wakeEntry.revealed = true; controller.lastRevealed = wakeEntry
        precondition(controller.pinnedFocusTarget === wakeEntry, "Escape mode must select the revealed stash for keyboard-focus restoration")
        let outside = CGPoint(x: controller.visibleScreen(for: wakeEntry).midX, y: controller.visibleScreen(for: wakeEntry).midY)
        wakeEntry.geometry.didPresent(CGRect(x: outside.x - 200, y: outside.y - 200, width: 100, height: 100))
        func pinClick(_ type: CGEventType, pid: pid_t, button: CGMouseButton = .left) -> CGEvent {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: outside, mouseButton: button)!
            event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid)); return event
        }
        let foreignPID: pid_t = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier ?? 1
        precondition(controller.handlePinnedPointer(type: .leftMouseDown, event: pinClick(.leftMouseDown, pid: foreignPID)), "Outside clicks must be suppressed before they can transfer focus")
        precondition(controller.handlePinnedPointer(type: .leftMouseDragged, event: pinClick(.leftMouseDragged, pid: foreignPID)), "A blocked click must consume its drag continuation")
        precondition(controller.handlePinnedPointer(type: .leftMouseUp, event: pinClick(.leftMouseUp, pid: foreignPID)) && controller.blockedPinButtons.isEmpty, "Blocked clicks must consume mouse-up without leaving a stuck button")
        wakeEntry.geometry.didPresent(CGRect(x: outside.x - 50, y: outside.y - 50, width: 100, height: 100))
        precondition(controller.handlePinnedPointer(type: .leftMouseDown, event: pinClick(.leftMouseDown, pid: foreignPID)), "An overlapping foreign app must not gain focus even inside the pinned window's cached bounds")
        _ = controller.handlePinnedPointer(type: .leftMouseUp, event: pinClick(.leftMouseUp, pid: foreignPID))
        precondition(!controller.handlePinnedPointer(type: .leftMouseDown, event: pinClick(.leftMouseDown, pid: record.pid)), "The pinned app and its dialogs must remain interactive")
        let indicatorButton = IndicatorButton(title: "", target: nil, action: nil)
        indicatorButton.edge = .left
        indicatorButton.thickness = 4
        indicatorButton.showIcon = true
        indicatorButton.iconSize = 32
        indicatorButton.icon = probeIcon
        let probeTab = TabPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        probeTab.contentView = indicatorButton
        let probeEntry = StashedWindow(element: AXUIElementCreateApplication(record.pid), recovery: record, edge: .left,
            screen: flip(screen, primaryHeight: controller.primaryHeight), tab: probeTab, scope: wakeScope)
        let secondTabFrame = CGRect(x: screen.minX, y: screen.midY - 120, width: 44, height: 240)
        probeTab.place(at: secondTabFrame)
        probeTab.orderFrontRegardless()
        controller.entries = [wakeEntry, probeEntry]
        let transparentTabPoint = CGPoint(x: secondTabFrame.maxX - 8, y: secondTabFrame.minY + 12)
        let iconScreenRect = probeTab.convertToScreen(indicatorButton.convert(indicatorButton.iconHitFrame, to: nil))
        let iconTabPoint = CGPoint(x: iconScreenRect.midX, y: iconScreenRect.midY)
        let pinnedTransparentEvent = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
            mouseCursorPosition: CGPoint(x: transparentTabPoint.x, y: controller.primaryHeight - transparentTabPoint.y), mouseButton: .left)!
        pinnedTransparentEvent.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(foreignPID))
        let pinnedIconEvent = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
            mouseCursorPosition: CGPoint(x: iconTabPoint.x, y: controller.primaryHeight - iconTabPoint.y), mouseButton: .left)!
        pinnedIconEvent.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(foreignPID))
        precondition(controller.handlePinnedPointer(type: .leftMouseDown, event: pinnedTransparentEvent),
            "Transparent indicator padding must not count as an interactive indicator hit in Escape mode")
        _ = controller.handlePinnedPointer(type: .leftMouseUp, event: pinClick(.leftMouseUp, pid: foreignPID))
        precondition(!controller.handlePinnedPointer(type: .leftMouseDown, event: pinnedIconEvent),
            "The visible indicator icon must remain clickable in Escape mode")
        controller.preferences.dismissMode = .pointerLeaves
        controller.preferences.waitForStationaryCursor = false
        precondition(controller.outsideClickTargets(at: transparentTabPoint).first === wakeEntry,
            "Clicking transparent indicator padding must still dismiss a revealed window in cursor mode")
        precondition(controller.outsideClickTargets(at: iconTabPoint).isEmpty,
            "Clicking a visible indicator icon must keep the revealed stash workflow intact")
        probeTab.close()
        controller.entries = [wakeEntry]
        wakeEntry.revealed = false
        precondition(controller.pinnedFocusTarget == nil, "Hidden stashes must never steal focus")
        wakeEntry.revealed = true; controller.preferences.dismissMode = .pointerLeaves
        precondition(controller.pinnedFocusTarget == nil, "Pointer-dismissal mode must retain ordinary focus behavior")
        controller.lastError = nil
        controller.preferences.hideDelay = 0
        controller.preferences.waitForStationaryCursor = false
        wakeEntry.element = AXUIElementCreateSystemWide()
        wakeEntry.geometry.didPresent(CGRect(x: -100000, y: -100000, width: 10, height: 10))
        wakeEntry.revealTriggerFrame = nil
        wakeEntry.pointerLeaveIntent = PointerLeaveIntent()
        wakeEntry.autoHideRetryAfter = 0
        controller.tick()
        let firstRetryAfter = wakeEntry.autoHideRetryAfter
        controller.tick()
        controller.tick()
        precondition(firstRetryAfter > ProcessInfo.processInfo.systemUptime
            && wakeEntry.autoHideRetryAfter == firstRetryAfter
            && controller.lastError != nil,
            "Failed background auto-hide retries must back off without repeating on every tick")
        wakeEntry.element = AXUIElementCreateApplication(record.pid)
        wakeEntry.autoHideRetryAfter = 0
        wakeEntry.revealed = false
        controller.systemWillSleep()
        precondition(controller.wakeRecoveryWork == nil, "Sleeping again must cancel queued wake repairs")
        precondition(controller.isSleeping && controller.timer == nil && controller.pointerWork == nil)
        controller.systemDidWake()
        let pendingWake = controller.wakeRecoveryWork
        controller.systemDidWake()
        precondition(pendingWake?.isCancelled == true && controller.wakeRecoveryWork != nil, "A later wake/unlock must replace the stale recovery job")
        precondition(!controller.isSleeping && controller.nextMaintenance == 0)
        controller.systemWillSleep()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        precondition(!wakeTab.isVisible && controller.wakeRecoveryWork == nil, "Cancelled wake jobs must not resurrect notes during a subsequent sleep")
        controller.stopActivity(); wakeTab.close(); wakeScope.marker.close(); controller.entries = []
        print("Passed actual note independence, edge movement, post-drag hover, window alignment, top/bottom layering, return slides, idle, and sleep/wake checks.")
    }
}
