import ApplicationServices
import AppKit
import Foundation
import ShotCore

// Serialize remote IPC, cancel obsolete samples, and never wait for a target
// process on the main thread. The frozen window list bypasses our own panels.
actor AccessibilityDetector {
    private var applications: [pid_t: AXUIElement] = [:]
    private var retryUntil: [pid_t: TimeInterval] = [:]

    private func application(for pid: pid_t) -> AXUIElement {
        if let app = applications[pid] { return app }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.04)
        applications[pid] = app

        // Electron can initially expose only the window and web area. Opt in
        // to its accessibility tree on demand, only for the hovered process.
        if let bundle = NSRunningApplication(processIdentifier: pid)?.bundleURL,
           FileManager.default.fileExists(atPath: bundle.appendingPathComponent(
            "Contents/Frameworks/Electron Framework.framework").path) {
            let key = "AXManualAccessibility" as CFString
            var enabled: CFTypeRef?
            AXUIElementCopyAttributeValue(app, key, &enabled)
            if enabled as? Bool != true,
               AXUIElementSetAttributeValue(app, key, kCFBooleanTrue) == .success {
                retryUntil[pid] = ProcessInfo.processInfo.systemUptime + 0.3
            }
        }
        return app
    }

    func elements(at point: CGPoint, window: WindowInfo) async -> [Candidate] {
        guard !Task.isCancelled, window.pid != getpid() else { return [] }
        let app = application(for: window.pid)
        let result = hitTest(app, at: point, window: window)
        if !result.isEmpty { retryUntil[window.pid] = nil }
        guard let deadline = retryUntil[window.pid], ProcessInfo.processInfo.systemUptime < deadline,
              !Task.isCancelled else { return result }
        // Let Chromium finish constructing its tree. The visual candidates
        // remain usable and a newer pointer sample cancels this wait.
        do { try await Task.sleep(for: .milliseconds(90)) } catch { return [] }
        return hitTest(app, at: point, window: window)
    }

    private func hitTest(_ application: AXUIElement, at point: CGPoint, window: WindowInfo) -> [Candidate] {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit) == .success
        else { return [] }

        let keys = [kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXParentAttribute] as CFArray
        let controls = ["AXButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXComboBox",
                        "AXPopUpButton", "AXLink", "AXSlider", "AXImage", "AXMenuItem", "AXSwitch",
                        "AXDisclosureTriangle", "AXSegmentedControl", "AXTab"]
        var result: [Candidate] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 0.08
        for _ in 0..<18 {
            guard let current = hit, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { break }
            AXUIElementSetMessagingTimeout(current, 0.04)
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(current, keys, [], &values) == .success,
                  let values = values as? [AnyObject], values.count == 4 else { break }
            let role = values[2] as? String ?? ""
            if role == "AXWindow" || role == "AXApplication" { break }
            var origin = CGPoint.zero
            var size = CGSize.zero
            if CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID(),
               AXValueGetValue(values[0] as! AXValue, .cgPoint, &origin),
               AXValueGetValue(values[1] as! AXValue, .cgSize, &size),
               size.width > 0, size.height > 0 {
                let rect = CGRect(origin: origin, size: size).intersection(window.rect)
                if rect.contains(point), rect.width * rect.height < window.rect.width * window.rect.height * 0.98 {
                    let control = controls.contains(role) || (role == "AXTextArea" && rect.height <= 64)
                    let score = control ? 0.97 : (role == "AXStaticText" ? 0.73 : 0.69)
                    result.append(Candidate(rect, control ? .control : .group, score))
                }
            }
            guard CFGetTypeID(values[3]) == AXUIElementGetTypeID() else { break }
            hit = (values[3] as! AXUIElement)
        }
        return result
    }
}
