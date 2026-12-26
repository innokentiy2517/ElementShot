import AppKit
import SwiftUI
import ShotCore
import OSLog

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var initialCheck: CapturePreparation?
    private var item: NSStatusItem!
    private var shortcut: HotKey!
    private var settings: NSWindow?
    private var capture: CaptureSession?
    private var loadingEscape: HotKey?
    private var loading: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var exportTail: Task<Void, Never>?
    private var feedback: Task<Void, Never>?
    private var exportNumber = 0
    private var busy: Bool { loading != nil || capture != nil }
    private var shortcutActive = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Preferences.register()
        if CommandLine.arguments.contains("--check-capture") || CommandLine.arguments.contains("--check-overlay") {
            OverlayCheck().run(initialCheck)
            initialCheck = nil
            return
        }
        let main = NSMenu()
        let appMenu = NSMenu()
        let appItem = main.addItem(withTitle: "ElementShot", action: nil, keyEquivalent: "")
        appMenu.addItem(withTitle: "Настройки…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Завершить ElementShot", action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = main
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        shortcut = HotKey { [weak self] in self?.toggle() }
        shortcutActive = shortcut.register(.saved)
        buildMenu()
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.screensDidSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(cancelCapture), name: event, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(cancelCapture),
                                               name: NSApplication.didChangeScreenParametersNotification,
                                               object: nil)
        if !shortcutActive { showError("Сочетание \(Shortcut.saved.description) занято. Выберите другое в настройках.") }
        if !CGPreflightScreenCaptureAccess() || !shortcutActive { showSettings() }
    }

    private func buildMenu() {
        let menu = NSMenu()
        let header = NSMenuItem(title: "ElementShot", action: nil, keyEquivalent: "")
        menu.addItem(header)
        for (index, mode) in Mode.allCases.enumerated() {
            let suffix = mode == .smart && shortcutActive ? "    \(Shortcut.saved.description)" : ""
            let entry = menu.addItem(withTitle: mode.rawValue + suffix, action: #selector(fromMenu(_:)),
                                     keyEquivalent: "")
            entry.tag = index
            entry.target = self
            let icon = ["viewfinder", "rectangle.dashed", "macwindow", "display"][index]
            entry.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Настройки…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Завершить ElementShot", action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q")
        item.menu = menu
        resetStatus()
    }

    private func resetStatus() {
        feedback?.cancel()
        item.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "ElementShot")
        item.button?.toolTip = shortcutActive ? "ElementShot  \(Shortcut.saved.description)" : "ElementShot"
    }

    private func indicate(_ message: String, error: Bool = false) {
        feedback?.cancel()
        item.button?.image = NSImage(systemSymbolName: error ? "exclamationmark.triangle" : "checkmark.circle.fill",
                                     accessibilityDescription: message)
        item.button?.toolTip = message
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(error ? 6 : 1)) } catch { return }
            self?.resetStatus()
        }
    }

    @objc private func fromMenu(_ sender: NSMenuItem) {
        let mode = Mode.allCases[sender.tag]
        // Let AppKit remove the tracking menu before requesting a still image.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.toggle(mode) }
    }

    @objc private func showSettings() {
        if settings == nil {
            let root = SettingsView { [weak self] shortcut in
                guard let self, self.shortcut.register(shortcut) else { return false }
                UserDefaults.standard.set(shortcut.key, forKey: "key")
                UserDefaults.standard.set(shortcut.mask, forKey: "modifiers")
                self.shortcutActive = true
                self.buildMenu()
                return true
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.title = "ElementShot"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settings = window
        }
        NSApp.activate()
        settings?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !busy { showSettings() }
        return true
    }

    @objc private func cancelCapture() {
        loading?.cancel()
        endLoading()
        capture?.cancel()
    }

    private func endLoading() {
        timeout?.cancel()
        timeout = nil
        loading = nil
        loadingEscape = nil
    }

    private func toggle(_ mode: Mode = .smart) {
        if busy { cancelCapture(); return }
        let preparation = CapturePreparation()
        resetStatus()
        loadingEscape = HotKey.cancelLoading { [weak self] in self?.cancelCapture() }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, self?.loading != nil else { return }
            self?.cancelCapture()
            self?.showError("Нет ответа от службы записи экрана. Проверьте разрешение и повторите захват.")
        }
        loading = Task { [weak self] in
            do {
                let (snapshot, panels, preferences) = try await preparation.finish()
                guard let self, !Task.isCancelled else { return }
                self.endLoading()
                self.capture = CaptureSession(snapshot: snapshot, preferences: preferences, mode: mode) {
                    [weak self] rect, error in
                    self?.capture = nil
                    if let error {
                        if preferences.diagnostics { Metrics.log.error("\(error, privacy: .public)") }
                        self?.indicate(error, error: true)
                        NSSound.beep()
                    }
                    guard let rect else { return }
                    self?.enqueue(snapshot.desktop, rect: rect, preferences: preferences)
                }
                self.capture?.show(on: preparation.screens, started: preparation.started, prepared: panels)
            } catch CapturePreparation.Failure.screenAccess {
                guard !Task.isCancelled, let self else { return }
                self.endLoading()
                self.showSettings()
                if !CGRequestScreenCaptureAccess() { openPrivacy("ScreenCapture") }
            } catch {
                guard !Task.isCancelled else { return }
                self?.endLoading()
                self?.showError("Не удалось получить снимок. \(error.localizedDescription)")
            }
        }
    }

    // Keep rapid captures in order: a slow full-screen PNG must never replace
    // a newer button crop on the pasteboard. Encoding runs outside MainActor.
    private func enqueue(_ desktop: Desktop, rect: CGRect, preferences: Preferences) {
        let previous = exportTail
        exportNumber += 1
        let number = exportNumber
        let start = Metrics.now
        exportTail = Task { [weak self] in
            await previous?.value
            do {
                try await preferences.output.export(desktop: desktop, rect: rect)
                if preferences.diagnostics { Metrics.log.notice("Export in \(Metrics.ms(start)) ms") }
                if let self, number == self.exportNumber, !self.busy {
                    let size = desktop.outputSize(rect)
                    let result = preferences.output.clipboard ? "Скопировано" : "PNG сохранён"
                    self.indicate("\(result) · \(Int(size.width)) × \(Int(size.height)) px")
                }
            } catch {
                if self?.busy == true { self?.indicate(error.localizedDescription, error: true) }
                else { self?.showError(error.localizedDescription) }
            }
            if self?.exportNumber == number { self?.exportTail = nil }
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "ElementShot"
        alert.informativeText = message
        alert.addButton(withTitle: "Понятно")
        NSApp.activate()
        alert.runModal()
    }
}
