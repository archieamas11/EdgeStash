import AppKit
import QuartzCore
import EdgeStashCore

private final class HitProxyView: NSView {
    weak var button: IndicatorButton?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { button?.menu }
    override func mouseDown(with event: NSEvent) { button?.handleMouseDown(with: event, from: self) }
}

private final class HitTargetPanel: NSPanel {
    let proxy = HitProxyView()
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = TabPanel.indicatorLevel
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        collectionBehavior = [.transient, .ignoresCycle]
        contentView = proxy
    }
    required init?(coder: NSCoder) { nil }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class TabPanel: NSPanel {
    static let indicatorLevel = NSWindow.Level(rawValue:
        Int(min(CGWindowLevelForKey(.mainMenuWindow), CGWindowLevelForKey(.dockWindow))) - 1)

    private var slideTimer: Timer?
    private var slideDisplayLink: AnyObject?
    private var slideOrigin: CGRect = .zero
    private var slideTarget: CGRect?
    private var slideStarted: Double = 0
    private var slideDuration: Double = 0
    private var slideEaseInOut = false
    private var isExitingState = false
    private var barHitPanel: HitTargetPanel?
    private var iconHitPanel: HitTargetPanel?
    var isSliding: Bool { slideTimer != nil || slideDisplayLink != nil }
    var isExiting: Bool { isExitingState && isSliding }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var contentView: NSView? {
        didSet { syncHitPanels() }
    }

    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        level = Self.indicatorLevel
        collectionBehavior = [.transient, .ignoresCycle]
        hasShadow = true
    }
    required init?(coder: NSCoder) { nil }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func setIndicatorEdge(_ edge: Edge) {
        if level != Self.indicatorLevel { level = Self.indicatorLevel }
        syncHitPanels()
    }

    func ownsWindowNumber(_ number: Int) -> Bool {
        if number == windowNumber { return true }
        return [barHitPanel, iconHitPanel].contains { panel in
            guard let panel, panel.isVisible else { return false }
            return panel.windowNumber == number
        }
    }

    func interactiveScreenFrames() -> [CGRect] {
        guard let button = contentView as? IndicatorButton else { return [frame] }
        return button.interactiveRects.map { convertToScreen(button.convert($0, to: nil)) }
    }

    func containsInteractivePoint(_ point: CGPoint) -> Bool {
        isVisible && !isExiting && interactiveScreenFrames().contains { $0.contains(point) }
    }

    func syncHitPanels() {
        guard let button = contentView as? IndicatorButton else {
            detachHitPanels()
            return
        }
        // Keep the backing panel click-through so transparent padding around thin bars never swallows clicks.
        if !ignoresMouseEvents { ignoresMouseEvents = true }
        guard isVisible, !isExitingState else {
            detachHitPanels()
            return
        }
        syncHitPanel(&barHitPanel, localRect: button.barHitFrame, button: button)
        syncHitPanel(&iconHitPanel, localRect: button.iconHitFrame, button: button)
    }

    private func syncHitPanel(_ slot: inout HitTargetPanel?, localRect: CGRect, button: IndicatorButton) {
        let screenRect = localRect.isEmpty ? .zero : convertToScreen(button.convert(localRect, to: nil))
        guard !screenRect.isEmpty else {
            if let panel = slot {
                if panel.parent === self { removeChildWindow(panel) }
                if panel.isVisible { panel.orderOut(nil) }
            }
            return
        }
        let panel = slot ?? HitTargetPanel()
        slot = panel
        panel.proxy.button = button
        if panel.proxy.toolTip != button.toolTip { panel.proxy.toolTip = button.toolTip }
        if panel.level != level { panel.level = level }
        if panel.frame != screenRect { panel.setFrame(screenRect, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if panel.parent !== self { addChildWindow(panel, ordered: .above) }
    }

    private func detachHitPanels() {
        for panel in [barHitPanel, iconHitPanel] {
            guard let panel else { continue }
            if panel.parent === self { removeChildWindow(panel) }
            if panel.isVisible { panel.orderOut(nil) }
        }
    }

    private func closeHitPanels() {
        detachHitPanels()
        barHitPanel?.close(); barHitPanel = nil
        iconHitPanel?.close(); iconHitPanel = nil
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        syncHitPanels()
    }

    override func setFrameOrigin(_ point: NSPoint) {
        super.setFrameOrigin(point)
        syncHitPanels()
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        syncHitPanels()
    }

    func cancelSlide() {
        slideTimer?.invalidate(); slideTimer = nil
        if #available(macOS 14.0, *), let link = slideDisplayLink as? CADisplayLink {
            link.invalidate()
        }
        slideDisplayLink = nil
        slideTarget = nil
        slideEaseInOut = false
        isExitingState = false
        if !(contentView is IndicatorButton) { ignoresMouseEvents = false }
        syncHitPanels()
    }

    func place(at target: CGRect, animated: Bool = false, duration: Double = 0) {
        if isSliding, slideTarget == target { return }
        if animated, duration > 0, isVisible, !isExiting, frame != target {
            cancelSlide()
            startSlide(from: frame, to: target, duration: duration, easeInOut: false)
            return
        }
        cancelSlide()
        if frame != target { setFrame(target, display: true) }
    }

    func present(at target: CGRect, from origin: CGRect? = nil, duration: Double = 0) {
        cancelSlide()
        guard let origin, duration > 0 else { place(at: target); orderFrontRegardless(); return }
        setFrame(origin, display: true); orderFrontRegardless()
        startSlide(from: origin, to: target, duration: duration, easeInOut: false)
    }

    func slideOut(to target: CGRect, duration: Double) {
        guard isVisible else { return }
        cancelSlide()
        isExitingState = true
        if !(contentView is IndicatorButton) { ignoresMouseEvents = true }
        syncHitPanels()
        startSlide(from: frame, to: target, duration: duration, easeInOut: true)
    }

    private func startSlide(from origin: CGRect, to target: CGRect, duration: Double, easeInOut: Bool) {
        slideOrigin = origin
        slideTarget = target
        slideStarted = ProcessInfo.processInfo.systemUptime
        slideDuration = max(0.01, duration)
        slideEaseInOut = easeInOut
        if #available(macOS 14.0, *),
           let screen = self.screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(target) || $0.frame.intersects(origin) })
            ?? NSScreen.main ?? NSScreen.screens.first {
            let link = screen.displayLink(target: self, selector: #selector(stepSlide))
            link.add(to: .main, forMode: .common)
            slideDisplayLink = link
        } else {
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                self.stepSlide()
            }
            slideTimer = timer; RunLoop.main.add(timer, forMode: .common)
        }
    }

    @objc private func stepSlide() {
        guard let target = slideTarget else { cancelSlide(); return }
        let progress = min(1, (ProcessInfo.processInfo.systemUptime - slideStarted) / slideDuration)
        let eased: Double
        if slideEaseInOut {
            // Smooth ease-in-out for exiting indicators so they tuck away cleanly.
            eased = progress < 0.5
                ? 4 * progress * progress * progress
                : 1 - pow(-2 * progress + 2, 3) / 2
        } else {
            // Crisp quartic ease-out for entering and slot-repositioning slides.
            eased = 1 - pow(1 - progress, 4)
        }
        let next = CGRect(
            x: slideOrigin.minX + (target.minX - slideOrigin.minX) * eased,
            y: slideOrigin.minY + (target.minY - slideOrigin.minY) * eased,
            width: slideOrigin.width + (target.width - slideOrigin.width) * eased,
            height: slideOrigin.height + (target.height - slideOrigin.height) * eased
        )
        if next.size == frame.size {
            setFrameOrigin(next.origin)
        } else {
            setFrame(next, display: true)
        }
        if progress >= 1 {
            if isExiting { orderOut(nil) }
            else { cancelSlide() }
        }
    }

    override func orderOut(_ sender: Any?) {
        cancelSlide()
        super.orderOut(sender)
        syncHitPanels()
    }
    override func close() {
        cancelSlide()
        closeHitPanels()
        super.close()
    }
}

private final class ScopeWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// This ordered, transparent window retains desktop membership independently of hidden indicators.
final class StashScope {
    let marker: NSWindow
    var isActive: Bool { marker.isOnActiveSpace }

    init(screen: NSRect) {
        marker = ScopeWindow(contentRect: NSRect(x: screen.midX, y: screen.midY, width: 1, height: 1),
            styleMask: .borderless, backing: .buffered, defer: false)
        marker.alphaValue = 0
        marker.ignoresMouseEvents = true
        marker.canHide = false
        marker.isReleasedWhenClosed = false
        marker.isExcludedFromWindowsMenu = true
        marker.collectionBehavior = [.stationary, .ignoresCycle]
        marker.orderFrontRegardless()
    }
}

func dominantAppIconColor(_ icon: NSImage?) -> NSColor? {
    guard let icon, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let side = 32
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    guard let cgContext = CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side * 4, space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    let nsContext = NSGraphicsContext(cgContext: cgContext, flipped: false)
    NSGraphicsContext.current = nsContext
    icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    nsContext.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()

    var buckets: [Int: (count: Int, red: CGFloat, green: CGFloat, blue: CGFloat)] = [:]
    for offset in stride(from: 0, to: bytes.count, by: 4) {
        let a = CGFloat(bytes[offset + 3]) / 255.0
        guard a > 0.5 else { continue }
        let r = min(1, CGFloat(bytes[offset]) / (255.0 * a))
        let g = min(1, CGFloat(bytes[offset + 1]) / (255.0 * a))
        let b = min(1, CGFloat(bytes[offset + 2]) / (255.0 * a))
        let maxC = max(r, max(g, b))
        guard maxC > 0.15 else { continue }
        let minC = min(r, min(g, b))
        let saturation = (maxC - minC) / maxC
        guard saturation > 0.2 else { continue }
        let key = (Int(r * 7) << 6) | (Int(g * 7) << 3) | Int(b * 7)
        var bucket = buckets[key] ?? (0, 0, 0, 0)
        bucket.count += 1; bucket.red += r; bucket.green += g; bucket.blue += b
        buckets[key] = bucket
    }
    guard let best = buckets.sorted(by: { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }).first?.value else { return nil }
    let count = CGFloat(best.count)
    return NSColor(srgbRed: best.red / count, green: best.green / count, blue: best.blue / count, alpha: 1)
}

private final class IndicatorLayer: NSView {
    var drawing: (() -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { drawing?() }
}

final class IndicatorButton: NSButton {
    override var isFlipped: Bool { false }
    var icon: NSImage? { didSet { (window as? TabPanel)?.syncHitPanels() } }
    var showIcon = true { didSet { (window as? TabPanel)?.syncHitPanels() } }
    var iconSize: CGFloat = 32 { didSet { (window as? TabPanel)?.syncHitPanels() } }
    var iconOffset: CGFloat = 0 { didSet { (window as? TabPanel)?.syncHitPanels() } }
    var usesGlass = false
    var cornerRadius: CGFloat = 8
    var moveModifiers: NSEvent.ModifierFlags = .shift
    var onMoveStarted: (() -> Void)?
    private var moveGesture = false
    var onDragChanged: ((CGPoint) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?
    private var mouseOrigin: CGPoint?
    private var originalCenter = CGPoint.zero
    private(set) var isDragging = false
    var count = 1
    var edge: Edge = .left { didSet { (window as? TabPanel)?.syncHitPanels() } }
    var thickness: CGFloat = 24 { didSet { (window as? TabPanel)?.syncHitPanels() } }
    var tint = NSColor.systemTeal
    override var toolTip: String? {
        didSet { (window as? TabPanel)?.syncHitPanels() }
    }

    private let surface = IndicatorLayer()
    private let artwork = IndicatorLayer()
    private var material: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
        surface.wantsLayer = true
        surface.layer?.masksToBounds = true
        surface.drawing = { [weak self] in self?.drawBar() }
        artwork.drawing = { [weak self] in self?.drawArtwork() }
        addSubview(surface); addSubview(artwork)
    }
    required init?(coder: NSCoder) { nil }

    var barFrame: CGRect {
        switch edge {
        case .left: return CGRect(x: 0, y: 0, width: thickness, height: bounds.height)
        case .right: return CGRect(x: bounds.maxX - thickness, y: 0, width: thickness, height: bounds.height)
        case .top: return CGRect(x: 0, y: bounds.maxY - thickness, width: bounds.width, height: thickness)
        case .bottom: return CGRect(x: 0, y: 0, width: bounds.width, height: thickness)
        }
    }

    static func topHoverFrame(in frame: CGRect, thickness: CGFloat) -> CGRect {
        // Keep the hit area reachable at the physical edge, including its upper boundary.
        let depth = max(10, thickness)
        return CGRect(x: frame.minX, y: frame.maxY - depth, width: frame.width, height: depth + 1)
    }

    var barHitFrame: CGRect {
        if thickness > 0 { return barFrame.intersection(bounds) }
        if !showIcon || icon == nil { return bounds }
        return .zero
    }

    var iconHitFrame: CGRect {
        guard showIcon, icon != nil else { return .zero }
        return iconTileFrame.intersection(bounds)
    }

    var interactiveRects: [CGRect] {
        [barHitFrame, iconHitFrame].filter { !$0.isEmpty }
    }

    var activationRects: [CGRect] {
        var regions: [CGRect] = []
        let bar = barFrame.intersection(bounds)
        if edge == .top {
            regions.append(Self.topHoverFrame(in: bounds, thickness: thickness))
        } else if thickness > 0 && !bar.isEmpty {
            regions.append(bar)
        }
        if showIcon, icon != nil {
            let tile = iconTileFrame.intersection(bounds)
            if !tile.isEmpty { regions.append(tile) }
        }
        if regions.isEmpty && thickness <= 0 {
            switch edge {
            case .left: regions.append(CGRect(x: 0, y: 0, width: 1, height: bounds.height))
            case .right: regions.append(CGRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height))
            case .top: break
            case .bottom: regions.append(CGRect(x: 0, y: 0, width: bounds.width, height: 1))
            }
        }
        return regions
    }

    private func barRadius(in rect: CGRect) -> CGFloat { min(cornerRadius, rect.width / 2, rect.height / 2) }

    private func extendedSurface(in rect: CGRect) -> CGRect {
        let radius = barRadius(in: rect)
        // Clip the outer corners past the display edge; only the inward corners remain rounded.
        switch edge {
        case .left: return CGRect(x: rect.minX - radius, y: rect.minY, width: rect.width + radius, height: rect.height)
        case .right: return CGRect(x: rect.minX, y: rect.minY, width: rect.width + radius, height: rect.height)
        case .top: return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + radius)
        case .bottom: return CGRect(x: rect.minX, y: rect.minY - radius, width: rect.width, height: rect.height + radius)
        }
    }

    private func barPath(in rect: CGRect) -> NSBezierPath {
        let radius = barRadius(in: rect)
        return NSBezierPath(roundedRect: extendedSurface(in: rect), xRadius: radius, yRadius: radius)
    }

    private func containsClick(at point: CGPoint) -> Bool {
        guard bounds.contains(point) else { return false }
        if !iconHitFrame.isEmpty, iconHitFrame.contains(point) { return true }
        let bar = barFrame
        if thickness > 0 && bar.contains(point) && barPath(in: bar).contains(point) { return true }
        return thickness <= 0 && (!showIcon || icon == nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard containsClick(at: convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        surface.frame = barFrame; artwork.frame = bounds
        if usesGlass && thickness > 0 && material == nil {
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.style = .regular; glass.tintColor = nil
                material = glass
            } else {
                let glass = NSVisualEffectView()
                glass.material = .hudWindow; glass.blendingMode = .behindWindow; glass.state = .active
                material = glass
            }
            surface.addSubview(material!)
        }
        material?.isHidden = !usesGlass || thickness <= 0
        material?.frame = extendedSurface(in: surface.bounds)
        let radius = barRadius(in: surface.bounds)
        if #available(macOS 26.0, *), let glass = material as? NSGlassEffectView { glass.cornerRadius = radius }
        if let fallback = material as? NSVisualEffectView {
            fallback.wantsLayer = true; fallback.layer?.cornerRadius = radius; fallback.layer?.masksToBounds = true
        }
        surface.needsDisplay = true; artwork.needsDisplay = true
        (window as? TabPanel)?.syncHitPanels()
    }

    override func draw(_ dirtyRect: NSRect) {}

    private func drawBar() {
        guard !usesGlass, thickness > 0 else { return }
        tint.setFill()
        barPath(in: surface.bounds).fill()
    }

    var iconTileFrame: CGRect {
        let vertical = edge == .left || edge == .right
        let side = max(0, min(iconSize, (vertical ? bounds.height : bounds.width) - 12))
        let center = max(side / 2 + 6, thickness / 2) + iconOffset
        switch edge {
        case .left: return CGRect(x: center - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        case .right: return CGRect(x: bounds.maxX - center - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        case .top: return CGRect(x: bounds.midX - side / 2, y: bounds.maxY - center - side / 2, width: side, height: side)
        case .bottom: return CGRect(x: bounds.midX - side / 2, y: center - side / 2, width: side, height: side)
        }
    }

    private func screenLocation(for event: NSEvent) -> CGPoint {
        if event.timestamp == 0, let eventWindow = event.window {
            return eventWindow.convertPoint(toScreen: event.locationInWindow)
        }
        return NSEvent.mouseLocation
    }

    override func mouseDown(with event: NSEvent) {
        handleMouseDown(with: event, from: self)
    }

    func handleMouseDown(with event: NSEvent, from sourceView: NSView? = nil) {
        if event.modifierFlags.contains(.control) && !event.modifierFlags.contains(moveModifiers) {
            if let menu { NSMenu.popUpContextMenu(menu, with: event, for: sourceView ?? self) }
            return
        }
        mouseOrigin = screenLocation(for: event)
        originalCenter = window?.convertPoint(toScreen: convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)) ?? .zero
        isDragging = false
        moveGesture = event.modifierFlags.contains(moveModifiers)
        if moveGesture { onMoveStarted?() }
        // NSButton consumes tracking events; explicitly keep this gesture until mouse-up.
        while let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp { mouseUp(with: next); break }
            mouseDragged(with: next)
            window?.displayIfNeeded()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = mouseOrigin else { return }
        let point = screenLocation(for: event)
        let delta = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        if hypot(delta.x, delta.y) >= 4 { isDragging = true }
        if isDragging && moveGesture { onDragChanged?(CGPoint(x: originalCenter.x + delta.x, y: originalCenter.y + delta.y)) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let origin = mouseOrigin else { return }
        let didDrag = isDragging
        isDragging = false
        let screenPoint = screenLocation(for: event)
        if didDrag && moveGesture {
            onDragEnded?(CGPoint(x: originalCenter.x + screenPoint.x - origin.x, y: originalCenter.y + screenPoint.y - origin.y))
        } else if !moveGesture && !didDrag, let window {
            let localPoint = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            if containsClick(at: localPoint) {
                performClick(nil)
            }
        }
        mouseOrigin = nil; isDragging = false; moveGesture = false
    }

    private func drawArtwork() {
        let tile = iconTileFrame
        if showIcon, tile.width > 0 { icon?.draw(in: tile) }
        if count > 1 {
            let text = String(count) as NSString
            let color = tint.usingColorSpace(.sRGB) ?? .systemTeal
            let brightness = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: usesGlass ? NSColor.labelColor : (brightness > 0.6 ? NSColor.black : NSColor.white)]
            let size = text.size(withAttributes: attributes)
            let position = CGPoint(x: showIcon ? max(2, bounds.maxX - size.width - 3) : bounds.midX - size.width / 2,
                y: showIcon ? max(2, bounds.maxY - size.height - 2) : bounds.midY - size.height / 2)
            text.draw(at: position, withAttributes: attributes)
        }

    }
}
