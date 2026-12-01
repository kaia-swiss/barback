// Barback — hides chosen menu bar icons behind a dot.
//
// macOS 27 broke the "wide divider" trick used by Ice and Hidden Bar on screens without a notch.
// Barback instead flips the same switch as System Settings › Menu Bar › "Allow in the Menu Bar":
// the `isAllowed` flag per app in Control Center's `trackedApplications` list. MenuBarAgent
// watches that list and removes or re-adds the app's icon within a second.
//
// The dot is the divider: apps whose icon sits left of it get hidden (Cmd-drag icons to sort them).
// Click the dot: show the hidden icons (they hide again after 10 s).
// Right-click (or Ctrl-click): Open at Login, Quit.
// Quitting (or SIGTERM) shows everything again; a crash is repaired at the next launch.

import AppKit
import ServiceManagement
import os

let log = Logger(subsystem: "swiss.kaia.barback", category: "app")

// MARK: - Control Center's "Allow in the Menu Bar" list

/// Reads and writes `trackedApplications` in the `group.com.apple.controlcenter` preferences through
/// cfprefsd, so MenuBarAgent sees the change. The `…WithContainer` functions are private CoreFoundation
/// API; access to the protected group container comes from a one-time file grant (see `Access`).
enum MenuBarList {
    static let domain = "group.com.apple.controlcenter" as CFString
    static let containerPath = NSHomeDirectory() + "/Library/Group Containers/group.com.apple.controlcenter"
    static let fileURL = URL(fileURLWithPath: containerPath + "/Library/Preferences/group.com.apple.controlcenter.plist")
    static let key = "trackedApplications" as CFString

    private typealias CopyFn = @convention(c) (CFString, CFString, CFString, CFString, CFString) -> Unmanaged<CFPropertyList>?
    private typealias SetFn = @convention(c) (CFString, CFPropertyList?, CFString, CFString, CFString, CFString) -> Void
    private typealias SyncFn = @convention(c) (CFString, CFString, CFString, CFString) -> DarwinBoolean
    private static let lib = dlopen(nil, RTLD_NOW)
    private static let copyFn = dlsym(lib, "_CFPreferencesCopyValueWithContainer").map { unsafeBitCast($0, to: CopyFn.self) }
    private static let setFn = dlsym(lib, "_CFPreferencesSetValueWithContainer").map { unsafeBitCast($0, to: SetFn.self) }
    private static let syncFn = dlsym(lib, "_CFPreferencesSynchronizeWithContainer").map { unsafeBitCast($0, to: SyncFn.self) }

    /// The list as alternating [key, value, key, value, …]; nil without access.
    static func read() -> [Any]? {
        guard let copyFn,
              let raw = copyFn(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, containerPath as CFString)?
                  .takeRetainedValue() as? Data
        else { return nil }
        return try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [Any]
    }

    private static func bundleID(ofKey key: Any) -> String? {
        ((key as? [String: Any])?["bundle"] as? [String: Any])?["_0"] as? String
    }

    /// Bundle IDs of all apps in the list.
    static func bundleIDs() -> [String] {
        guard let list = read() else { return [] }
        return stride(from: 0, to: list.count - 1, by: 2).compactMap { bundleID(ofKey: list[$0]) }
    }

    /// Sets `isAllowed` for the given apps. Returns the apps that actually changed, nil on failure.
    @discardableResult
    static func setAllowed(_ allowed: Bool, for ids: Set<String>) -> Set<String>? {
        guard var list = read(), let setFn, let syncFn else { return nil }
        var changed = Set<String>()
        for i in stride(from: 0, to: list.count - 1, by: 2) {
            guard let id = bundleID(ofKey: list[i]), ids.contains(id),
                  var value = list[i + 1] as? [String: Any],
                  (value["isAllowed"] as? Bool) != allowed
            else { continue }
            value["isAllowed"] = allowed
            list[i + 1] = value
            changed.insert(id)
        }
        guard !changed.isEmpty else { return changed }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) else { return nil }
        setFn(key, data as CFData, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, containerPath as CFString)
        _ = syncFn(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, containerPath as CFString)
        log.notice("isAllowed=\(allowed, privacy: .public) for \(changed.sorted().joined(separator: ","), privacy: .public)")
        return changed
    }
}

// MARK: - One-time access to the protected list

enum Access {
    private static let bookmarkKey = "listBookmark"

    /// Re-opens access granted in an earlier launch.
    static func restore() {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale) else {
            log.error("bookmark did not resolve")
            return
        }
        let ok = url.startAccessingSecurityScopedResource()
        log.notice("bookmark restored: \(ok, privacy: .public), stale: \(stale, privacy: .public)")
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope) {
            UserDefaults.standard.set(fresh, forKey: bookmarkKey)
        }
    }

    static var granted: Bool { MenuBarList.read() != nil }

    /// Asks the user to pick the list file once.
    static func request() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.message = "Barback needs this one file to hide menu bar icons the way System Settings does. "
            + "“group.com.apple.controlcenter.plist” is selected — click Open."
        panel.prompt = "Open"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = MenuBarList.fileURL
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        if let data = try? url.bookmarkData(options: .withSecurityScope) {
            UserDefaults.standard.set(data, forKey: bookmarkKey)
            log.notice("bookmark saved")
        } else {
            log.error("bookmark could not be created")
        }
        return granted
    }
}

// MARK: - Which icons sit left of the dot

/// Reads icon positions through Accessibility. Only meaningful while every icon is shown:
/// icons of switched-off apps keep reporting their old position.
enum Positions {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that leads to Privacy & Security › Accessibility.
    static func askOnce() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    /// Apps from the list whose icon sits left of the dot; nil without Accessibility.
    static func appsLeft(of dot: NSRect, among listed: Set<String>) -> Set<String>? {
        guard trusted else { return nil }
        let dotOffset = offsetFromRightEdge(dot.midX)
        var left = Set<String>()
        for app in NSWorkspace.shared.runningApplications where app.processIdentifier != getpid() {
            guard let id = listedID(of: app, among: listed) else { continue }
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.5)
            for icon in children(of: attribute(element, "AXExtrasMenuBar")) {
                guard let x = midX(of: icon) else { continue }
                if offsetFromRightEdge(x) > dotOffset { left.insert(id) }
            }
        }
        return left
    }

    /// The listed bundle ID an app's icon belongs to: the app itself or the app it is nested in
    /// (Docker's icon comes from Docker Desktop.app inside Docker.app, Xcode's from Xcode Service.app).
    static func listedID(of app: NSRunningApplication, among listed: Set<String>) -> String? {
        var url = app.bundleURL
        while let current = url, current.path != "/" {
            if current.pathExtension == "app", let id = Bundle(url: current)?.bundleIdentifier, listed.contains(id) {
                return id
            }
            url = current.deletingLastPathComponent()
        }
        return nil
    }

    /// Distance from the right edge of the screen the point is on. Icons line up from the right on every
    /// display, so this compares positions even when Accessibility reports another display than the dot's.
    static func offsetFromRightEdge(_ x: CGFloat) -> CGFloat {
        let screen = NSScreen.screens.first { $0.frame.minX <= x && x < $0.frame.maxX } ?? NSScreen.screens.first
        return (screen?.frame.maxX ?? 0) - x
    }

    private static func attribute(_ element: AXUIElement?, _ name: String) -> AXUIElement? {
        guard let element else { return nil }
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(of element: AXUIElement?) -> [AXUIElement] {
        guard let element else { return [] }
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    private static func midX(of element: AXUIElement) -> CGFloat? {
        var position: AnyObject?, size: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return point.x + extent.width / 2
    }
}

// MARK: - The dot

final class Barback: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var isHidden = false
    var rehideTimer: Timer?
    var signalSources: [DispatchSourceSignal] = []
    let defaults = UserDefaults.standard
    let ownID = Bundle.main.bundleIdentifier ?? "swiss.kaia.barback"

    /// Apps left of the dot at the last hide. Used as is while Accessibility is off.
    var chosen: Set<String> {
        get { Set(defaults.stringArray(forKey: "chosen") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "chosen") }
    }

    /// Apps Barback switched off and must switch on again. Persisted, so a crash is repaired at next launch.
    var hiddenByBarback: Set<String> {
        get { Set(defaults.stringArray(forKey: "hiddenByBarback") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "hiddenByBarback") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        handle(SIGTERM) { [weak self] in self?.showAll(); exit(0) }
        handle(SIGUSR1) { [weak self] in self?.toggle() }   // `pkill -USR1 -x Barback` toggles (scripts, Raycast)

        Access.restore()
        guard Access.granted || Access.request() else {
            log.error("no access to the menu bar list")
            updateIcon()
            return
        }
        if !Positions.trusted { Positions.askOnce() }
        showAll()   // repair leftovers from a crash
        updateIcon()
        // Icons that were just switched back on need a moment before their positions are current.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.hide() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        showAll()
    }

    private func handle(_ sig: Int32, _ action: @escaping () -> Void) {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler(handler: action)
        source.resume()
        signalSources.append(source)
    }

    // MARK: Hide / show

    @objc func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            toggle()
        }
    }

    func toggle() {
        isHidden ? show() : hide()
    }

    func hide() {
        rehideTimer?.invalidate()
        // Positions are only current while everything is shown.
        if !isHidden, let dot = item.button?.window?.frame,
           let left = Positions.appsLeft(of: dot, among: Set(MenuBarList.bundleIDs())) {
            chosen = left
            log.notice("left of dot: \(left.sorted().joined(separator: ","), privacy: .public)")
        }
        guard let changed = MenuBarList.setAllowed(false, for: chosen.subtracting([ownID])) else {
            NSSound.beep()
            return
        }
        hiddenByBarback = hiddenByBarback.union(changed)
        isHidden = true
        updateIcon()
    }

    func show() {
        showAll()
        isHidden = false
        updateIcon()
        rehideTimer?.invalidate()
        rehideTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in self?.rehideWhenIdle() }
    }

    /// Switches on everything Barback switched off. Apps the user switched off in System Settings stay off.
    func showAll() {
        let ids = hiddenByBarback
        guard !ids.isEmpty, MenuBarList.setAllowed(true, for: ids) != nil else { return }
        hiddenByBarback = []
    }

    /// Hides again, but not while the pointer is on the menu bar or a menu is open.
    func rehideWhenIdle() {
        guard isHidden == false else { return }
        if pointerOnMenuBar() || menuIsOpen() {
            rehideTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in self?.rehideWhenIdle() }
            return
        }
        hide()
    }

    func pointerOnMenuBar() -> Bool {
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) else { return false }
        let barHeight = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
        return p.y >= screen.frame.maxY - barHeight
    }

    func menuIsOpen() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return windows.contains { ($0[kCGWindowLayer as String] as? Int) == menuLevel }
    }

    // MARK: Icon

    func updateIcon() {
        item.button?.image = Self.dot(filled: isHidden)
        item.button?.toolTip = isHidden ? "Barback: icons hidden — click to show" : "Barback: icons shown"
    }

    /// The dot: 9 pt circle in a 20 pt template image, filled or with a 1.5 pt outline.
    static func dot(filled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            let circle = NSRect(x: 5.5, y: 5.5, width: 9, height: 9)
            NSColor.black.set()
            if filled {
                NSBezierPath(ovalIn: circle).fill()
            } else {
                let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                ring.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: Menu

    func showMenu() {
        let menu = NSMenu()
        let hint = NSMenuItem(title: "Icons left of the dot get hidden — ⌘-drag to sort", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        if !Access.granted {
            let none = NSMenuItem(title: "No access to the menu bar list — relaunch Barback to grant it", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        if !Positions.trusted {
            let ax = NSMenuItem(title: "Allow Accessibility to sort by position…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            ax.target = self
            menu.addItem(ax)
        }

        menu.addItem(.separator())
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        let quit = NSMenuItem(title: "Quit Barback (shows all icons)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)

        if let button = item.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
        }
    }

    @objc func openAccessibilitySettings() {
        Positions.askOnce()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            log.error("login item: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }
}

// MARK: - Start

let app = NSApplication.shared
let barback = Barback()
barback.item.autosaveName = "BarbackDot"
app.delegate = barback
app.setActivationPolicy(.accessory)
app.run()
