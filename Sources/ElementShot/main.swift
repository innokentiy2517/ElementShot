import AppKit

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    // Only an explicit live check starts a grab at launch. Overlap the
    // first screenshot with the rest of AppKit launch, including TCC checks.
    if CommandLine.arguments.contains("--check-capture") {
        delegate.initialCheck = CapturePreparation()
    }
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { application.run() }
}
