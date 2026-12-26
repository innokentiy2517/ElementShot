import AppKit
import Carbon
import ApplicationServices

// A one-shot test driver, with no background agent, input recording, or
// arbitrary key commands. Only an isolated Postman instance is eligible.
func stop(_ reason: String) -> Never {
    print("STOP \(reason)")
    exit(1)
}

func pause(_ duration: Double) {
    RunLoop.current.run(until: Date().addingTimeInterval(duration))
}

let args = CommandLine.arguments
let operation = args.count > 1 ? args[1] : "status"
let permitted = CGPreflightPostEventAccess() && AXIsProcessTrusted()
if operation == "status" {
    print("Accessibility=\(AXIsProcessTrusted()) PostEvent=\(CGPreflightPostEventAccess())")
    exit(permitted ? 0 : 1)
}
guard permitted, args.count == 3, let pid = Int32(args[2]), pid > 1,
      let target = NSRunningApplication(processIdentifier: pid),
      target.bundleIdentifier == "com.postmanlabs.mac",
      target.bundleURL?.path == "/Applications/Postman.app" else { stop("No eligible Postman") }

func isolated(_ pid: pid_t) -> Bool {
    let check = Process(), pipe = Pipe()
    check.executableURL = URL(fileURLWithPath: "/bin/ps")
    check.arguments = ["-ww", "-p", String(pid), "-o", "command="]
    check.standardOutput = pipe
    do { try check.run() } catch { return false }
    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
    check.waitUntilExit()
    guard check.terminationStatus == 0, let line = String(data: bytes, encoding: .utf8) else { return false }
    let pattern = #"^/Applications/Postman\.app/Contents/MacOS/Postman --user-data-dir=/private/tmp/ElementShot-Postman\.[A-Za-z0-9]{8} --no-first-run$"#
    return line.trimmingCharacters(in: .whitespacesAndNewlines).range(of: pattern, options: .regularExpression) != nil
}
guard isolated(pid) else { stop("Not the isolated profile") }
let expectedPath = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("ElementShot.app").standardizedFileURL
let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: "local.elementshot.app")
guard candidates.count == 1, let shot = candidates.first,
      shot.bundleURL?.standardizedFileURL.path == expectedPath.path else { stop("Check running ElementShot path") }
let shotPID = shot.processIdentifier

func active() -> Bool {
    !target.isTerminated && !shot.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
}
func hasPanels() -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements], kCGNullWindowID) as? [[String:Any]] ?? []
    return windows.contains {
        ($0[kCGWindowOwnerPID as String] as? Int32) == shotPID &&
        ($0[kCGWindowLayer as String] as? Int) == NSWindow.Level.screenSaver.rawValue
    }
}
func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    AXUIElementCopyAttributeValue(element, key as CFString, &result)
    return result
}
let manage = ["primary","secondary","window","focus"].contains(operation)
if manage {
    guard !hasPanels() else { stop("Capture in progress") }
    _ = target.activate(options: [.activateAllWindows])
    pause(0.55)
}
guard active() else { stop("Test Postman not frontmost") }
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 0.4)
if manage {
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    pause(0.45)
}
guard let axWindow = value(app, kAXFocusedWindowAttribute), CFGetTypeID(axWindow) == AXUIElementGetTypeID() else {
    stop("Missing focused Postman window")
}
let window = axWindow as! AXUIElement
func isFull() -> Bool { value(window, "AXFullScreen") as? Bool == true }
func setFull(_ desired: Bool) {
    guard isFull() != desired else { return }
    guard active(), AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString,
                desired ? kCFBooleanTrue : kCFBooleanFalse) == .success else { stop("Cannot change fullscreen") }
    pause(1.25)
    guard isFull() == desired else { stop("Space did not settle") }
}
if operation == "primary" || operation == "secondary" {
    let index = operation == "primary" ? 0 : 1
    let screens = NSScreen.screens
    guard screens.indices.contains(index),
          let number = screens[index].deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    else { stop("Missing display") }
    let bounds = CGDisplayBounds(number.uint32Value)
    setFull(false)
    var desired = CGPoint(x: bounds.minX + 60, y: bounds.minY + 64)
    guard active(), AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString,
        AXValueCreate(.cgPoint, &desired)!) == .success else { stop("Cannot move Postman") }
    pause(0.45)
    setFull(true)
} else if operation == "window" { setFull(false) }
var origin = CGPoint.zero, size = CGSize.zero
guard let pos = value(window, kAXPositionAttribute), let sz = value(window, kAXSizeAttribute),
      CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(sz) == AXValueGetTypeID(),
      AXValueGetValue(pos as! AXValue, .cgPoint, &origin), AXValueGetValue(sz as! AXValue, .cgSize, &size)
else { stop("No window geometry") }
let box = CGRect(origin: origin, size: size)
print("TestPID=\(pid) fullScreen=\(isFull()) bounds=\(box)")
if manage {
    print("DONE active=\(active()) panels=\(hasPanels())")
    exit(0)
}
guard isFull(), active(), size.width >= 1200, size.height >= 730 else { stop("Need full-screen Postman") }

// Fixed test paths cross cell boundaries in the parameters table and avoid
// the Send button, sidebar, tab strip and draggable splitters.
let reverse = operation.hasSuffix("-reverse")
let a = reverse ? CGPoint(x: 1091, y: 477) : CGPoint(x: 565, y: 354)
let b = reverse ? CGPoint(x: 488, y: 349) : CGPoint(x: 1012, y: 491)
let from = CGPoint(x: origin.x+a.x,y: origin.y+a.y)
let to = CGPoint(x: origin.x+b.x,y: origin.y+b.y)
let source = CGEventSource(stateID: .hidSystemState)
let marker: Int64 = 0x45534447
func atOrigin() -> Bool {
    guard let p = CGEvent(source:nil)?.location else { return false }
    return hypot(p.x-from.x, p.y-from.y) < 1
}
func checkStart() {
    guard active(), !CGEventSource.buttonState(.combinedSessionState, button: .left),
          !CGEventSource.buttonState(.combinedSessionState, button: .right) else { stop("Input busy") }
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(app, Float(from.x), Float(from.y), &hit) == .success, let hit,
          ["AXGroup","AXStaticText","AXCell","AXRow","AXTextField","AXTextArea"].contains(value(hit,kAXRoleAttribute) as? String ?? "")
    else { stop("Start is not a table or text region") }
}
func key(_ keyCode: Int, flags:CGEventFlags = []) {
    guard active() else { stop("Lost test window") }
    for down in [true,false] {
        let event=CGEvent(keyboardEventSource:source,virtualKey:CGKeyCode(keyCode),keyDown:down)!
        event.flags=flags
        event.post(tap:.cghidEventTap)
        pause(0.04)
    }
}

// Choose an empty sidebar filter so even the positive control cannot trigger
// a request. Never read or log the contents of the request editor.
func sidebarFilter() -> AXUIElement? {
    var pending = [window]
    var seen = 0
    while let element = pending.popLast(), seen < 800 {
        seen += 1
        let role = value(element, kAXRoleAttribute) as? String
        if role == "AXTextField",
           let pos = value(element, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
           let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() {
            var p = CGPoint.zero
            var s = CGSize.zero
            if AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s),
               (0...100).contains(p.x - box.minX), (80...230).contains(p.y - box.minY),
               (140...370).contains(s.width), (14...50).contains(s.height) {
                return element
            }
        }
        let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        pending.append(contentsOf: children.reversed())
    }
    return nil
}

func focused(_ field: AXUIElement) -> Bool {
    guard let current = value(app, kAXFocusedUIElementAttribute) else { return false }
    return CFEqual(current, field)
}

func prepareSpace() {
    guard !hasPanels(), let field = sidebarFilter(),
          (value(field, kAXValueAttribute) as? String) == "" else { stop("No empty sidebar filter") }
    if !focused(field) {
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        pause(0.25)
    }
    guard focused(field) else { stop("Cannot focus the filter") }
    print("Filter focused and empty")
}

// Count only marked Space events addressed to one of the two test processes.
// The listeners exist only for the duration of one synthetic key pair.
final class SpaceDelivery {
    static let tag: Int64 = 0x45535350
    private var down = 0
    private var up = 0
    private var port: CFMachPort?

    func attach(_ pid: pid_t) {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        port = CGEvent.tapCreateForPid(pid: pid, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, kind, event, context in
                if let context, event.getIntegerValueField(.eventSourceUserData) == SpaceDelivery.tag,
                   event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Space) {
                    let counts = Unmanaged<SpaceDelivery>.fromOpaque(context).takeUnretainedValue()
                    if kind == .keyDown { counts.down += 1 }
                    if kind == .keyUp { counts.up += 1 }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port else { stop("Space listener unavailable") }
        let listener = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)!
        CFRunLoopAddSource(CFRunLoopGetCurrent(), listener, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func end(_ name: String) {
        guard let port, CGEvent.tapIsEnabled(tap: port) else { stop("Inactive Space listener") }
        CFMachPortInvalidate(port)
        print("\(name) Space down=\(down) up=\(up)")
    }
}

func testSpace(withOverlay: Bool) {
    guard hasPanels() == withOverlay, let field = sidebarFilter(),
          (value(field, kAXValueAttribute) as? String) == "",
          withOverlay || focused(field) else { stop("Wrong overlay state or filter not empty") }
    let postman = SpaceDelivery(), panels = SpaceDelivery()
    postman.attach(pid)
    panels.attach(shotPID)
    guard active(), isFull(), hasPanels() == withOverlay,
          withOverlay || focused(field) else { stop("Focus changed") }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Space), keyDown: down)!
        event.flags = []
        event.setIntegerValueField(.eventSourceUserData, value: SpaceDelivery.tag)
        event.post(tap: .cghidEventTap)
        pause(0.055)
    }
    pause(0.35)
    postman.end("Postman")
    panels.end("ElementShot")
    let after = value(field, kAXValueAttribute) as? String
    print("Filter empty=\(after == "") singleSpace=\(after == " ")")
    if after == " " && active() && !hasPanels() && focused(field) {
        AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, "" as CFString)
        pause(0.2)
        print("Filter restored=\((value(field, kAXValueAttribute) as? String) == "")")
    }
}

final class Deliveries {
    var down=0, drag=0, up=0
    var port:CFMachPort?
    func attach(_ pid: pid_t) {
        let mask:CGEventMask = (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        port=CGEvent.tapCreateForPid(pid:pid,place:.tailAppendEventTap,options:.listenOnly,eventsOfInterest:mask,
            callback:{ _, type, event, context in
                if let context,event.getIntegerValueField(.eventSourceUserData)==marker {
                    let tally=Unmanaged<Deliveries>.fromOpaque(context).takeUnretainedValue()
                    switch type {
                    case .leftMouseDown: tally.down+=1
                    case .leftMouseDragged: tally.drag+=1
                    case .leftMouseUp: tally.up+=1
                    default: break
                    }
                }
                return Unmanaged.passUnretained(event)
            },userInfo:Unmanaged.passUnretained(self).toOpaque())
        guard let port else { stop("Cannot verify event delivery") }
        let listener=CFMachPortCreateRunLoopSource(kCFAllocatorDefault,port,0)!
        CFRunLoopAddSource(CFRunLoopGetCurrent(),listener,.commonModes)
        CGEvent.tapEnable(tap:port,enable:true)
    }
    func end(_ name:String) {
        if let port { CFMachPortInvalidate(port) }
        print("\(name) down=\(down) drag=\(drag) up=\(up)")
    }
}
func mouse(_ kind: CGEventType, _ pt: CGPoint) {
    let event=CGEvent(mouseEventSource:source,mouseType:kind,mouseCursorPosition:pt,mouseButton:.left)!
    event.flags=[]
    event.setIntegerValueField(.mouseEventClickState,value:1)
    event.setIntegerValueField(.eventSourceUserData,value:marker)
    event.post(tap:.cghidEventTap)
}
func drag(withOverlay:Bool) {
    checkStart()
    guard atOrigin(),hasPanels()==withOverlay else { stop("Window or pointer moved") }
    let postman=Deliveries(), panels=Deliveries()
    postman.attach(pid)
    panels.attach(shotPID)
    defer { postman.end("Postman");panels.end("ElementShot") }
    var last=from
    mouse(.leftMouseDown,last)
    defer { mouse(.leftMouseUp,last);pause(0.6) }
    pause(0.05)
    for i in 1...14 {
        guard active(),hasPanels()==withOverlay else {print("ABORT unexpected focus");return}
        let f=CGFloat(i)/14
        last=CGPoint(x:(from.x+(to.x-from.x)*f).rounded(), y:(from.y+(to.y-from.y)*f).rounded())
        mouse(.leftMouseDragged,last)
        pause(0.033)
    }
    if withOverlay {
        pause(0.15)
        print("HELD")
        fflush(stdout)
        pause(2.0)
    }
}

print("Endpoints \(from.x) \(from.y) \(to.x) \(to.y)")
switch operation {
case "point-forward","point-reverse":
    guard !hasPanels() else {stop("Unexpected overlay")}
    checkStart()
    mouse(.mouseMoved,from)
    pause(0.6)
    guard atOrigin() else {stop("Could not position cursor")}
case "start-forward","start-reverse":
    guard !hasPanels(),atOrigin() else {stop("Wrong initial state")}
    key(kVK_ANSI_2,flags:[.maskCommand,.maskShift])
    pause(0.9)
case "drag-forward","drag-reverse": drag(withOverlay:true)
case "control-forward","control-reverse": drag(withOverlay:false)
case "prepare-space": prepareSpace()
case "space" where hasPanels(): testSpace(withOverlay: true)
case "control-space" where !hasPanels(): testSpace(withOverlay: false)
case "cancel" where hasPanels():key(kVK_Escape)
case "preflight": break
default: stop("Skipped operation")
}
pause(0.15)
print("DONE active=\(active()) panels=\(hasPanels())")
