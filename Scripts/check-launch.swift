#!/usr/bin/env swift
// Run from the project root with the menu bar agent stopped. Do not quit
// an existing process. The last newly launched instance stays running.
import AppKit
import Darwin

func fail(_ message: String) -> Never {
    print(message)
    exit(1)
}

func processAge(_ pid: pid_t) -> Int {
    var info = proc_bsdinfo()
    let bytes = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, bytes) == bytes else {
        fail("Cannot read the start time of ElementShot")
    }
    let birth = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6
    return Int(ceil((Date().timeIntervalSince1970 - birth) * 1000))
}

func pump(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

let args = CommandLine.arguments
guard args.count <= 2, let count = Int(args.dropFirst().first ?? "1"), (1...30).contains(count) else {
    fail("Usage: ./Scripts/check-launch.swift [1..30]")
}
let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("dist/ElementShot.app").standardizedFileURL
let identifier = "local.elementshot.app"
guard Bundle(url: url)?.bundleIdentifier == identifier else { fail("Build dist/ElementShot.app first") }
let config = NSWorkspace.OpenConfiguration()
config.activates = false
config.createsNewApplicationInstance = true
for index in 1...count {
    guard NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else {
        fail("ElementShot is already running. Existing process left untouched.")
    }
    var running: NSRunningApplication?
    let start = ProcessInfo.processInfo.systemUptime
    NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
        if let error { fail(error.localizedDescription) }
        running = app
    }
    while running?.isFinishedLaunching != true && ProcessInfo.processInfo.systemUptime - start < 5 {
        pump(0.002)
    }
    guard let app = running, app.isFinishedLaunching, app.bundleIdentifier == identifier,
          app.bundleURL?.standardizedFileURL.path == url.path else { fail("No matching process") }
    let duration = Int(ceil((ProcessInfo.processInfo.systemUptime - start) * 1000))
    print("sample=\(index) pid=\(app.processIdentifier) processToLaunch=\(processAge(app.processIdentifier))ms " +
          "requestToLaunch=\(duration)ms")
    if index < count {
        pump(0.4)
        guard app.terminate() else { fail("Could not stop the test process") }
        for _ in 0..<150 where !app.isTerminated { pump(0.02) }
        guard app.isTerminated else { fail("Test process is still running") }
        pump(0.5)
    }
}
