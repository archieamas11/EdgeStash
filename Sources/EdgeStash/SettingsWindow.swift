import AppKit
import ApplicationServices
import Carbon
import SwiftUI
import ServiceManagement
import EdgeStashCore

private final class IndicatorPreview: NSView {
    var preferences = Preferences() { didSet { needsLayout = true; needsDisplay = true } }
    private let sample = IndicatorButton(title: "", target: nil, action: nil)
    private let sampleIcon = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
    private lazy var sampleBrandColor: NSColor? = dominantAppIconColor(sampleIcon)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        sample.isBordered = false
        addSubview(sample)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let bar = Edge.left.tabFrame(screen: bounds.insetBy(dx: 6, dy: 6), index: 0, count: 1,
            length: preferences.fullEdgeIndicators ? bounds.height - 12 : preferences.indicatorHeight, width: preferences.indicatorWidth)
        sample.frame = Edge.left.indicatorPanelFrame(bar: bar, showIcon: preferences.showAppIcon, iconSize: preferences.appIconSize, iconOffset: preferences.appIconOffset)
        sample.edge = .left; sample.thickness = preferences.indicatorWidth
        sample.icon = sampleIcon; sample.showIcon = preferences.showAppIcon
        sample.iconOffset = preferences.appIconOffset; sample.iconSize = preferences.appIconSize; sample.usesGlass = preferences.glassIndicators
        sample.cornerRadius = preferences.indicatorCornerRadius
        sample.tint = preferences.useAppBrandColor ? sampleBrandColor ?? colorFromHex(preferences.indicatorColor) : colorFromHex(preferences.indicatorColor)
        sample.needsLayout = true; sample.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let text = "Sample window"
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: max(70, (bounds.width - size.width) / 2), y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

func colorFromHex(_ value: String) -> NSColor {
    let number = UInt32(value.dropFirst(), radix: 16) ?? 0x00A68A
    return NSColor(calibratedRed: CGFloat((number >> 16) & 255) / 255,
                   green: CGFloat((number >> 8) & 255) / 255, blue: CGFloat(number & 255) / 255, alpha: 1)
}

private func hexFromColor(_ value: NSColor) -> String {
    guard let rgb = value.usingColorSpace(.sRGB) else { return "#00A68A" }
    return String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                  Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
}

private func shortcutTitle(_ shortcut: Shortcut?) -> String {
    guard let shortcut else { return "Record Shortcut" }
    var title = ""
    if shortcut.modifiers & UInt32(controlKey) != 0 { title += "⌃" }
    if shortcut.modifiers & UInt32(optionKey) != 0 { title += "⌥" }
    if shortcut.modifiers & UInt32(shiftKey) != 0 { title += "⇧" }
    if shortcut.modifiers & UInt32(cmdKey) != 0 { title += "⌘" }
    let keys: [UInt32: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"−",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",36:"Return",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",48:"Tab",49:"Space",50:"`",51:"Delete",123:"←",124:"→",125:"↓",126:"↑"]
    return title + (keys[shortcut.keyCode] ?? "Key \(shortcut.keyCode)")
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case stash, shortcuts, appearance
    var id: Self { self }
    var title: String { switch self { case .stash: return "Stash"; case .shortcuts: return "Shortcuts"; case .appearance: return "Appearance" } }
    var symbol: String { switch self { case .stash: return "rectangle.trailinghalf.inset.filled"; case .shortcuts: return "command"; case .appearance: return "paintpalette" } }
}

struct SettingsApp: Identifiable, Equatable {
    let id: String
    let name: String
}

@MainActor final class SettingsModel: ObservableObject {
    @Published var preferences: Preferences
    @Published var apps: [SettingsApp] = []
    @Published var pane: SettingsPane? = .stash { didSet { if pane != oldValue { stopRecording() } } }
    @Published private(set) var recording: ShortcutAction?
    @Published private(set) var recordingError: String?
    @Published private(set) var loginStatus = SMAppService.Status.notRegistered
    @Published private(set) var loginError: String?
    @Published private(set) var accessibilityAllowed = false
    @Published private(set) var screenRecordingAllowed = false
    weak var window: NSWindow?
    let onEnableAccessibility: () -> Void
    let onEnableScreenRecording: () -> Void
    let onRestoreAll: () -> Void
    private let onChange: (Preferences) -> Void
    private var recorderMonitor: Any?

    init(preferences: Preferences, onChange: @escaping (Preferences) -> Void,
         onEnableAccessibility: @escaping () -> Void, onRestoreAll: @escaping () -> Void,
         onEnableScreenRecording: @escaping () -> Void) {
        self.preferences = preferences; self.onChange = onChange
        self.onEnableAccessibility = onEnableAccessibility; self.onRestoreAll = onRestoreAll
        self.onEnableScreenRecording = onEnableScreenRecording
        refreshAccess()
    }

    var supportsImageSlides: Bool { if #available(macOS 14, *) { return true }; return false }

    var launchesAtLogin: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            refreshAccess()
            if loginStatus != .requiresApproval || !enabled { loginError = error.localizedDescription }
        }
        refreshAccess()
    }

    func refreshAccess() {
        loginStatus = SMAppService.mainApp.status
        accessibilityAllowed = AXIsProcessTrusted()
        screenRecordingAllowed = supportsImageSlides && CGPreflightScreenCaptureAccess()
    }

    func update(preferences: Preferences, apps: [(id: String, name: String)]) {
        if self.preferences != preferences { self.preferences = preferences }
        let values = apps.map { SettingsApp(id: $0.id, name: $0.name) }
        if self.apps != values { self.apps = values }
    }

    func change(_ edit: (inout Preferences) -> Void) {
        var next = preferences; edit(&next); next.normalize()
        guard next != preferences else { return }
        preferences = next; onChange(next)
    }

    func binding<Value>(_ path: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { self.preferences[keyPath: path] }, set: { value in self.change { $0[keyPath: path] = value } })
    }

    func startRecording(_ action: ShortcutAction) {
        stopRecording(); recording = action
        recorderMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self, self.window?.isKeyWindow == true, self.recording != nil else { return false }
                self.record(event); return true
            }
            return consumed ? nil : event
        }
    }

    func record(_ event: NSEvent) {
        guard let action = recording else { return }
        if event.keyCode == 53 { stopRecording(); return }
        if event.keyCode == 51 || event.keyCode == 117 { change { $0.shortcuts.removeValue(forKey: action.rawValue) }; stopRecording(); return }
        let flags = event.modifierFlags
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        let shortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        if let error = shortcutValidationError(shortcut, action: action, in: preferences) { recordingError = error; return }
        change { $0.shortcuts[action.rawValue] = shortcut }; stopRecording()
    }

    func stopRecording() {
        if let recorderMonitor { NSEvent.removeMonitor(recorderMonitor) }
        recorderMonitor = nil; recording = nil; recordingError = nil
    }

    deinit { if let recorderMonitor { NSEvent.removeMonitor(recorderMonitor) } }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let model: SettingsModel

    init(preferences: Preferences, onChange: @escaping (Preferences) -> Void,
         onEnableAccessibility: @escaping () -> Void, onRestoreAll: @escaping () -> Void,
         onEnableScreenRecording: @escaping () -> Void = {}) {
        model = SettingsModel(preferences: preferences, onChange: onChange, onEnableAccessibility: onEnableAccessibility,
                              onRestoreAll: onRestoreAll, onEnableScreenRecording: onEnableScreenRecording)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "EdgeStash Settings"
        window.identifier = NSUserInterfaceItemIdentifier("EdgeStashSettings")
        window.contentMinSize = NSSize(width: 740, height: 560)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        super.init(window: window)
        model.window = window; window.delegate = self
        window.contentViewController = NSHostingController(rootView: SettingsRootView(model: model))
        window.setFrameAutosaveName("EdgeStashSettings")
        if !window.setFrameUsingName("EdgeStashSettings") { window.center() }
    }
    required init?(coder: NSCoder) { nil }
    func update(preferences: Preferences, apps: [(id: String, name: String)]) { model.update(preferences: preferences, apps: apps) }
    override func showWindow(_ sender: Any?) {
        model.refreshAccess(); super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender); NSApp.activate(ignoringOtherApps: true)
    }
    func windowDidBecomeKey(_ notification: Notification) { model.refreshAccess() }
    func windowDidResignKey(_ notification: Notification) { model.stopRecording() }
    func windowWillClose(_ notification: Notification) { model.stopRecording() }
}

@MainActor final class HelpPopoverState: ObservableObject {
    @Published var presented = false { didSet { if !presented { pinned = false } } }
    private(set) var pinned = false
    private var iconHovered = false
    private var contentHovered = false
    private var pending: DispatchWorkItem?

    func hoverIcon(_ inside: Bool) { iconHovered = inside; schedule() }
    func hoverContent(_ inside: Bool) { contentHovered = inside; schedule() }
    func click() {
        pending?.cancel()
        if presented && pinned { reset() } else { pinned = true; presented = true }
    }
    private func schedule() {
        pending?.cancel()
        let inside = iconHovered || contentHovered
        guard inside || !pinned else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.presented = self.iconHovered || self.contentHovered || self.pinned
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.25 : 0.2), execute: work)
    }
    func reset() { pending?.cancel(); pending = nil; pinned = false; iconHovered = false; contentHovered = false; presented = false }
    deinit { pending?.cancel() }
}

struct InfoButton: View {
    let title: String
    let detail: String
    @StateObject private var state: HelpPopoverState
    init(title: String, detail: String, state: HelpPopoverState? = nil) {
        self.title = title; self.detail = detail
        _state = StateObject(wrappedValue: state ?? HelpPopoverState())
    }
    var body: some View {
        Button { state.click() } label: {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("More about \(title)")
        .help("More about \(title)")
        .onHover { state.hoverIcon($0) }
        .popover(isPresented: $state.presented) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(detail).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).frame(width: 300, alignment: .leading)
            .onHover { state.hoverContent($0) }
        }
        .onDisappear { state.reset() }
    }
}

private struct SettingLabel: View {
    let title: String
    let detail: String
    init(_ title: String, _ detail: String) { self.title = title; self.detail = detail }
    var body: some View { HStack(spacing: 3) { Text(title); InfoButton(title: title, detail: detail) } }
}

private struct SettingRow<Content: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 12) {
            SettingLabel(title, detail)
            Spacer(minLength: 12)
            content()
        }
        .accessibilityElement(children: .contain)
    }
}

private struct IndicatorPreviewView: NSViewRepresentable {
    let preferences: Preferences
    func makeNSView(context: Context) -> IndicatorPreview { IndicatorPreview() }
    func updateNSView(_ view: IndicatorPreview, context: Context) { view.preferences = preferences }
}

private struct AccessStatus: View {
    let allowed: Bool
    let required: Bool
    var body: some View {
        Label(allowed ? "Allowed" : (required ? "Required" : "Not enabled"), systemImage: allowed ? "checkmark.circle.fill" : "circle")
            .font(.caption).foregroundStyle(allowed ? Color.secondary : (required ? Color.orange : Color.secondary))
    }
}

private struct SettingsRootView: View {
    @ObservedObject var model: SettingsModel
    private var versionText: String? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { "Version \($0)" }
    }
    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: $model.pane) { pane in
                Label(pane.title, systemImage: pane.symbol).tag(pane)
                    .padding(.vertical, 3).accessibilityLabel("\(pane.title) settings")
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 195, max: 230)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("EdgeStash").font(.callout.weight(.medium))
                    if let versionText { Text(versionText).font(.caption).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        } detail: {
            Group {
                switch model.pane ?? .stash {
                case .stash: stashPage
                case .shortcuts: shortcutsPage
                case .appearance: appearancePage
                }
            }
            .navigationTitle((model.pane ?? .stash).title)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 740, minHeight: 560)
    }

    private func toggle(_ title: String, _ path: WritableKeyPath<Preferences, Bool>, _ detail: String, enabled: Bool = true) -> some View {
        SettingRow(title: title, detail: detail) {
            Toggle(title, isOn: model.binding(path)).labelsHidden().toggleStyle(.switch).disabled(!enabled)
        }
    }

    private func measurement(_ title: String, _ path: WritableKeyPath<Preferences, Double>, range: ClosedRange<Double>, unit: String, detail: String, enabled: Bool = true) -> some View {
        SettingRow(title: title, detail: detail) {
            HStack(spacing: 10) {
                Slider(value: model.binding(path), in: range).frame(width: 135)
                    .accessibilityLabel(title).accessibilityValue(formatted(model.preferences[keyPath: path], unit: unit))
                TextField(title, value: model.binding(path), format: .number.precision(.fractionLength(unit == "s" ? 2 : 0)))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 64).accessibilityLabel("\(title) value")
                Text(unit).foregroundStyle(.secondary).frame(width: 20)
            }.disabled(!enabled)
        }
    }

    private func formatted(_ value: Double, unit: String) -> String {
        switch unit {
        case "%": return "\(Int(value.rounded()))%"
        case "pt": return "\(Int(value.rounded())) pt"
        case "ms": return "\(Int(value.rounded())) ms"
        default: return String(format: "%.2f s", value)
        }
    }

    private var stashPage: some View {
        Form {
            Section("General") {
                SettingRow(title: "Launch at login", detail: "Start EdgeStash in the background when you log in.") {
                    Toggle("Launch at login", isOn: Binding(get: { model.launchesAtLogin }, set: model.setLaunchAtLogin))
                        .labelsHidden().toggleStyle(.switch)
                }
                if model.loginStatus == .requiresApproval || model.loginError != nil {
                    SettingRow(title: model.loginError ?? "Allow EdgeStash in Login Items", detail: "Manage EdgeStash’s login permission in macOS System Settings.") {
                        Button("Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                toggle("Show menu bar icon", \.showMenuBarIcon, "With the icon hidden, open EdgeStash from Applications to reach Settings.")
                toggle("Enable stashing", \.enabled, "Turning this off restores all stashed windows.")
                toggle("Stack windows by app", \.stackByApp, "Group windows by app and edge on each display and desktop. Click the indicator to cycle the stack.")
            }
            Section("Reveal & dismiss") {
                toggle("Open on hover", \.openOnHover, "Hover over an indicator to reveal a window. Click to reveal or cycle windows any time.")
                measurement("Reveal delay", \.showDelay, range: 0...1, unit: "s", detail: "How long to hover before revealing a window.", enabled: model.preferences.openOnHover)
                toggle("Reveal only when cursor stops", \.waitForStationaryHover,
                       "Pause over an indicator to reveal. Clicking still opens the window immediately.",
                       enabled: model.preferences.openOnHover)
                if model.preferences.openOnHover && model.preferences.waitForStationaryHover {
                    measurement("Reveal pause", \.stationaryRevealMilliseconds, range: Preferences.stationaryDelayRange, unit: "ms",
                                detail: "How long the cursor must stay still over the indicator. This runs alongside the reveal delay.")
                }
                toggle("Haptic feedback on reveal", \.hapticOnReveal, "Feel a tap on supported trackpads when a window opens.")
                SettingRow(title: "Hide revealed windows", detail: "Cursor mode hides windows when you move away. In outside-click mode, the first click dismisses the stash and restores your previous focus. Escape mode pins the window until you press Escape.") {
                    Picker("Hide revealed windows", selection: model.binding(\.dismissMode)) {
                        Text("When the cursor leaves").tag(DismissMode.pointerLeaves)
                        Text("When clicking outside").tag(DismissMode.outsideClick)
                        Text("When pressing Escape").tag(DismissMode.escape)
                    }.labelsHidden().fixedSize()
                }
                measurement("Hide delay", \.hideDelay, range: 0...2, unit: "s", detail: "How long to wait after the cursor leaves the window and indicators.", enabled: model.preferences.dismissMode == .pointerLeaves)
                if model.preferences.dismissMode == .pointerLeaves {
                    toggle("Hide only when cursor stops", \.waitForStationaryCursor,
                           "Pause the cursor outside the window to hide it. Outside clicks use the same wait.")
                    if model.preferences.waitForStationaryCursor {
                        measurement("Hide pause", \.stationaryHideMilliseconds, range: Preferences.stationaryDelayRange, unit: "ms",
                                    detail: "How long the cursor must stay still outside the window and indicators. This runs alongside the hide delay.")
                    }
                }
            }
            Section("Motion") {
                toggle("Animate windows and indicators", \.animate, "Animate windows and slide indicators in and out. Respects macOS Reduce Motion.")
                SettingRow(title: "Window animation", detail: "Expand & shrink uses Screen Recording on macOS 14 or later. Without capture, the window slides.") {
                    Picker("Window animation", selection: model.binding(\.windowAnimation)) {
                        Text("Expand & shrink").tag(WindowAnimation.expand)
                        Text("Slide").tag(WindowAnimation.slide)
                    }.labelsHidden().fixedSize().disabled(!model.preferences.animate)
                }
                measurement("Animation duration", \.animationDuration, range: 0.1...0.6, unit: "s", detail: "How long the window takes to reveal or hide.", enabled: model.preferences.animate)
            }
            Section("Background effects") {
                toggle("Blur background", \.blurBackground, "Blur the desktop behind revealed windows. Respects macOS Reduce Transparency.")
                measurement("Blur strength", \.backgroundBlur, range: 0...100, unit: "%", detail: "Adjust the amount of background blur.", enabled: model.preferences.blurBackground)
                toggle("Dim background", \.dimBackground, "Darken the desktop behind revealed windows. Works with blur.")
                measurement("Dim strength", \.backgroundOpacity, range: 0...100, unit: "%", detail: "Adjust how much the background darkens.", enabled: model.preferences.dimBackground)
            }
            Section {
                SettingRow(title: "Accessibility", detail: "Allow EdgeStash to move, focus, and restore windows in other apps.") {
                    HStack(spacing: 10) { AccessStatus(allowed: model.accessibilityAllowed, required: true); Button("Accessibility…", action: model.onEnableAccessibility) }
                }
                SettingRow(title: "Screen Recording", detail: "Enable Expand & shrink and full top-edge slides on macOS 14 or later.") {
                    HStack(spacing: 10) { AccessStatus(allowed: model.screenRecordingAllowed, required: false); Button("Screen Recording…", action: model.onEnableScreenRecording).disabled(!model.supportsImageSlides) }
                }
                SettingRow(title: "Restore stashed windows", detail: "Return all stashed windows to their original positions at their current sizes.") { Button("Restore All", action: model.onRestoreAll) }
            } header: { Text("Access & recovery") } footer: {
                Text(model.supportsImageSlides ? "Window images stay on this Mac and are discarded after each animation." : "Window image animations require macOS 14 or later.")
            }
        }
        .formStyle(.grouped)
    }

    private func shortcutRow(_ action: ShortcutAction) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Button(model.recording == action ? "Press keys…" : shortcutTitle(model.preferences.shortcuts[action.rawValue])) { model.startRecording(action) }
                    .frame(width: 155).accessibilityLabel("Record shortcut for \(action.title)")
                Button {
                    model.stopRecording(); model.change { $0.shortcuts.removeValue(forKey: action.rawValue) }
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.borderless).help("Clear shortcut")
                .accessibilityLabel("Clear shortcut for \(action.title)")
                .disabled(model.preferences.shortcuts[action.rawValue] == nil)
            }
        } label: { Text(action.title) }
    }

    private var shortcutsPage: some View {
        Form {
            Section("Stash a window") {
                ForEach(Array(ShortcutAction.allCases.prefix(4)), id: \.rawValue) { shortcutRow($0) }
            }
            Section("Manage stashes") {
                ForEach(Array(ShortcutAction.allCases.suffix(3)), id: \.rawValue) { shortcutRow($0) }
            }
            Section {
                if let error = model.recordingError {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Shortcut error: \(error)")
                } else if let recording = model.recording {
                    Text("Recording \(recording.title). Press Escape to cancel or Delete to clear.").foregroundStyle(.secondary)
                } else {
                    Text("Click a shortcut, then press a key combination with Control, Option, or Command.").foregroundStyle(.secondary)
                }
                SettingRow(title: "Default shortcuts", detail: "Reset all key combinations. Clear a shortcut to turn it off.") { Button("Restore Defaults") { model.stopRecording(); model.change { $0.shortcuts = Preferences.defaultShortcuts } } }
            }
        }
        .formStyle(.grouped)
    }

    private var appearancePage: some View {
        VStack(spacing: 0) {
            GroupBox {
                IndicatorPreviewView(preferences: model.preferences).frame(height: 95)
            } label: { Text("Indicator preview").font(.callout).foregroundStyle(.secondary) }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            Form {
                Section("Size & shape") {
                    measurement("Thickness", \.indicatorWidth, range: 0...48, unit: "pt", detail: "Set to 0 for icon-only indicators. With icons off, a narrow invisible target remains.")
                    toggle("Use full edge", \.fullEdgeIndicators, "Share the available edge evenly between indicators. Turn off to set a custom length.")
                    measurement("Length", \.indicatorHeight, range: 24...320, unit: "pt", detail: "Set the size along the screen edge. Indicators can shrink to fit.", enabled: !model.preferences.fullEdgeIndicators)
                    measurement("Corner radius", \.indicatorCornerRadius, range: 0...24, unit: "pt", detail: "Round the corners that face the desktop.")
                    measurement("Gap", \.indicatorGap, range: 0...48, unit: "pt", detail: "Set spacing between indicators. Gaps can shrink on crowded edges.")
                    SettingRow(title: "Indicator positions", detail: "Remove manual placements and return to automatic spacing.") { Button("Reset Positions") { model.change { $0.indicatorAnchors = [:] } } }
                }
                Section("Moving indicators") {
                    SettingRow(title: "Drag key", detail: "Hold this key to move indicators and pause hover reveals. Full-edge indicators swap slots.") {
                        Picker("Drag key", selection: model.binding(\.indicatorDragModifier)) {
                            Text("Shift").tag("shift"); Text("Option").tag("option")
                            Text("Control").tag("control"); Text("Command").tag("command")
                        }.labelsHidden()
                    }
                }
                Section("App icons") {
                    toggle("Show app icon", \.showAppIcon, "Identify each indicator by its app icon.")
                    measurement("App icon size", \.appIconSize, range: 16...64, unit: "pt", detail: "Icons shrink to fit shorter indicators.", enabled: model.preferences.showAppIcon)
                    measurement("App icon offset", \.appIconOffset, range: -64...64, unit: "pt", detail: "Negative values move icons toward the screen edge. Positive values move them inward.", enabled: model.preferences.showAppIcon)
                }
                Section("Material") {
                    toggle("Liquid Glass indicators", \.glassIndicators, "Use Liquid Glass on macOS 26 or later and frosted glass on earlier versions.")
                }
                colorSection
            }
            .formStyle(.grouped)
        }
    }

    private var colorSection: some View {
        Section {
            toggle("Match app icon color", \.useAppBrandColor, "Use a prominent color from the app icon. Custom colors take priority.", enabled: !model.preferences.glassIndicators)
            SettingRow(title: "Default indicator color", detail: "Used when there’s no custom or matching app color.") { ColorPicker("Default indicator color", selection: colorBinding(nil), supportsOpacity: false).labelsHidden().disabled(model.preferences.glassIndicators) }
            ForEach(model.apps) { app in
                LabeledContent {
                    HStack(spacing: 10) {
                        ColorPicker("Indicator color for \(app.name)", selection: colorBinding(app.id), supportsOpacity: false).labelsHidden()
                        Button("Reset") { model.change { $0.appColors.removeValue(forKey: app.id) } }
                            .disabled(model.preferences.appColors[app.id] == nil).accessibilityLabel("Reset indicator color for \(app.name)")
                    }
                    .disabled(model.preferences.glassIndicators)
                } label: { Text(app.name) }
            }
        } header: { Text("Colors") } footer: {
            if model.preferences.glassIndicators { Text("Turn off Liquid Glass indicators to edit colors.") }
            else if model.apps.isEmpty { Text("Stash a window to set its app’s indicator color.") }
            else { Text("Reset a custom color to use the automatic color.") }
        }
    }

    private func colorBinding(_ appID: String?) -> Binding<Color> {
        Binding(get: {
            Color(nsColor: colorFromHex(appID.flatMap { model.preferences.appColors[$0] } ?? model.preferences.indicatorColor))
        }, set: { color in
            let value = hexFromColor(NSColor(color))
            model.change { if let appID { $0.appColors[appID] = value } else { $0.indicatorColor = value } }
        })
    }
}
