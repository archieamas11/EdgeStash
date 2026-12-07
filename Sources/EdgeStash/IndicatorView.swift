import AppKit
import EdgeStashCore

final class TabPanel: NSPanel {
    private static let horizontalLevel = NSWindow.Level(rawValue:
        Int(min(CGWindowLevelForKey(.mainMenuWindow), CGWindowLevelForKey(.dockWindow))) - 1)

    private var slideTimer: Timer?
    private var slideTarget: CGRect?
    var isSliding: Bool { slideTimer != nil }
    var isExiting: Bool { ignoresMouseEvents && isSliding }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        level = .popUpMenu
        collectionBehavior = [.transient, .ignoresCycle]
        hasShadow = true
    }
    required init?(coder: NSCoder) { nil }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func setIndicatorEdge(_ edge: Edge) {
        let indicatorLevel: NSWindow.Level = edge == .top || edge == .bottom ? Self.horizontalLevel : .popUpMenu
        if level != indicatorLevel { level = indicatorLevel }
    }

    func cancelSlide() {
        slideTimer?.invalidate(); slideTimer = nil; slideTarget = nil
        ignoresMouseEvents = false
    }

    func place(at target: CGRect) {
        if isSliding, slideTarget == target { return }
        cancelSlide()
        if frame != target { setFrame(target, display: true) }
    }

    func present(at target: CGRect, from origin: CGRect? = nil, duration: Double = 0) {
        cancelSlide()
        guard let origin, duration > 0 else { place(at: target); orderFrontRegardless(); return }
        setFrame(origin, display: true); orderFrontRegardless()
        startSlide(from: origin, to: target, duration: duration)
    }

    func slideOut(to target: CGRect, duration: Double) {
        guard isVisible else { return }
        cancelSlide()
        ignoresMouseEvents = true
        startSlide(from: frame, to: target, duration: duration)
    }

    private func startSlide(from origin: CGRect, to target: CGRect, duration: Double) {
        slideTarget = target
        let started = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - started) / duration)
            let next = slideFrame(from: origin, to: target, progress: progress)
            self.setFrameOrigin(next.origin)
            if progress >= 1 {
                if self.isExiting { self.orderOut(nil) }
                else { self.cancelSlide() }
            }
        }
        slideTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }

    override func orderOut(_ sender: Any?) { cancelSlide(); super.orderOut(sender) }
    override func close() { cancelSlide(); super.close() }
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
    guard let icon,
          let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: pixels) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.clear(CGRect(x: 0, y: 0, width: 32, height: 32))
    icon.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    var buckets: [Int: (count: Int, red: CGFloat, green: CGFloat, blue: CGFloat)] = [:]
    for y in 0..<32 {
        for x in 0..<32 {
            guard let color = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                  color.alphaComponent > 0.5, color.saturationComponent > 0.2,
                  color.brightnessComponent > 0.15 else { continue }
            let key = (Int(color.redComponent * 7) << 6) | (Int(color.greenComponent * 7) << 3) | Int(color.blueComponent * 7)
            var bucket = buckets[key] ?? (0, 0, 0, 0)
            bucket.count += 1; bucket.red += color.redComponent
            bucket.green += color.greenComponent; bucket.blue += color.blueComponent
            buckets[key] = bucket
        }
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
    var icon: NSImage?
    var showIcon = true
    var iconSize: CGFloat = 32
    var iconOffset: CGFloat = 0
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
    var edge: Edge = .left
    var thickness: CGFloat = 24
    var tint = NSColor.systemTeal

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
        if showIcon, icon != nil, iconTileFrame.contains(point) { return true }
        let bar = barFrame
        return thickness > 0 && bar.contains(point) && barPath(in: bar).contains(point)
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
    }

    override func draw(_ dirtyRect: NSRect) { artwork.needsDisplay = true }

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

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) && !event.modifierFlags.contains(moveModifiers) { super.rightMouseDown(with: event); return }
        mouseOrigin = window?.convertPoint(toScreen: event.locationInWindow)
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
        let point = window?.convertPoint(toScreen: event.locationInWindow) ?? origin
        let delta = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        if hypot(delta.x, delta.y) >= 4 { isDragging = true }
        if isDragging && moveGesture { onDragChanged?(CGPoint(x: originalCenter.x + delta.x, y: originalCenter.y + delta.y)) }
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseOrigin != nil else { return }
        let didDrag = isDragging
        isDragging = false
        if didDrag && moveGesture, let origin = mouseOrigin {
            let point = window?.convertPoint(toScreen: event.locationInWindow) ?? origin
            onDragEnded?(CGPoint(x: originalCenter.x + point.x - origin.x, y: originalCenter.y + point.y - origin.y))
        }
        else if !moveGesture && !didDrag && containsClick(at: convert(event.locationInWindow, from: nil)) {
            performClick(nil)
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
