import Foundation
import ShotCore

struct Failure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ ok: Bool, file: StaticString = #fileID, line: UInt = #line) throws {
    if !ok { throw Failure(description: "Failed at \(file):\(line)") }
}

func require<T>(_ value: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let value else { throw Failure(description: "Unexpected nil at \(file):\(line)") }
    return value
}

let tests: [(String, () throws -> Void)] = [
    ("Control ahead of its label, Shift-Tab reaches label", preferButtonOverCorroboratedLabel),
    ("Malformed candidates", rejectInvalidGeometry),
    ("Line within editor", preserveFineSelectionInTextEditor),
    ("Rounded Retina button", roundedControlsAndTitle),
    ("Pill-shaped button", pillShapedControl),
    ("Light UI @2x", { try lightAndDark(dark: false) }),
    ("Dark UI @2x", { try lightAndDark(dark: true) }),
    ("Low contrast, sensitivity and blank canvas", lowContrastAndEmpty),
    ("Outline and full-height separator", outlineAndSeparator),
    ("Mixed-scale display crop and composition", mixedDisplays),
    ("Fractional scale", fractionalScale),
    ("AX + image, duplicate removal and cycling", corroborationAndCycling),
    ("Moving to a sibling after Tab", hoverSiblingAfterTab),
    ("Postman field inside a high-confidence pane", lateControlInsidePane),
    ("New child at stationary pointer", lateChildAtStationaryCursor),
    ("Non-nested candidates and noise", filterCrossingStripsAndWeakEdges),
    ("Keyboard boundary adjustment", adjustClamped)
]
var failed = 0
for (name, test) in tests {
    do {
        try test()
        print("PASS  \(name)")
    } catch {
        failed += 1
        print("FAIL  \(name)  \(error)")
    }
}
print("\(tests.count - failed)/\(tests.count) passed")
if failed > 0 { exit(1) }
if CommandLine.arguments.contains("--benchmark") { try benchmark() }
