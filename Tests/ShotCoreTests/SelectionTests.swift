import Foundation
import ShotCore

private let screen = CGRect(x: 0, y: 0, width: 900, height: 600)
private let card = CGRect(x: 30, y: 40, width: 420, height: 270)
private let button = CGRect(x: 90, y: 130, width: 90, height: 40)
private let point = CGPoint(x: 115, y: 144)

func corroborationAndCycling() throws {
    var selection = Selection()
    let items = [Candidate(card, .shape, 0.9), Candidate(button, .control, 0.96),
                 Candidate(button.insetBy(dx: 1, dy: 1), .shape, 0.84),
                 Candidate(screen, .group, 0.8), Candidate(button, .group, 0.1)]
    selection.update(at: point, in: screen, candidates: items)
    try expect(selection.chain.count == 2)
    try expect(selection.current?.source == .hybrid)
    try expect(selection.current?.rect == button)
    selection.cycle(-1)
    try expect(selection.current?.rect == card)
    selection.update(at: CGPoint(x: 145, y: 154), in: screen, candidates: items)
    try expect(selection.current?.rect == card)
    selection.cycle(1)
    try expect(selection.current?.rect == button)
    selection.update(at: .zero, in: screen, candidates: items)
    try expect(selection.current == nil)
}

func filterCrossingStripsAndWeakEdges() throws {
    var selection = Selection()
    let v = CGRect(x: 106, y: 0, width: 20, height: 480)
    let choices = [Candidate(v, .shape, 0.75), Candidate(button, .control, 0.95),
                   Candidate(card, .group, 0.4)]
    selection.update(at: point, in: screen, candidates: choices)
    try expect(selection.chain.map(\.rect) == [button])
}

func hoverSiblingAfterTab() throws {
    let field = CGRect(x: 205, y: 130, width: 180, height: 40)
    let items = [Candidate(card, .shape, 0.85), Candidate(button, .control, 0.96),
                 Candidate(field, .control, 0.95)]
    var selection = Selection()
    selection.update(at: point, in: screen, candidates: items)
    selection.cycle(1)
    selection.update(at: CGPoint(x: 135, y: 148), in: screen, candidates: items)
    try expect(selection.current?.rect == card)
    selection.update(at: CGPoint(x: 255, y: 148), in: screen, candidates: items)
    try expect(selection.current?.rect == field)
    selection.cycle(-1)
    try expect(selection.current?.rect == card)
}

func lateControlInsidePane() throws {
    let bounds = CGRect(x: 0, y: 33, width: 1512, height: 949)
    let pane = CGRect(x: 0, y: 80, width: 1512, height: 878)
    let input = CGRect(x: 520, y: 226, width: 820, height: 35)
    let location = CGPoint(x: 872, y: 245)
    let visual = Candidate(pane, .shape, 0.86)
    let native = [Candidate(pane, .group, 0.69), Candidate(input, .group, 0.69)]
    for first in [[visual], native, [visual] + native] {
        var selection = Selection()
        selection.update(at: location, in: bounds, candidates: first)
        selection.update(at: location, in: bounds, candidates: [visual] + native)
        try expect(selection.current?.rect == input)
        selection.cycle(1)
        selection.update(at: location, in: bounds, candidates: [visual] + native)
        try expect(selection.current?.rect == pane)
    }
}

func lateChildAtStationaryCursor() throws {
    var selection = Selection()
    let parent = Candidate(card, .shape, 0.86)
    selection.update(at: point, in: screen, candidates: [parent])
    selection.update(at: point, in: screen, candidates: [parent, Candidate(button, .group, 0.69)])
    try expect(selection.current?.rect == button)
}

func adjustClamped() throws {
    try expect(adjusted(button, within: screen, edge: .top, by: 300).minY == 0)
    try expect(adjusted(button, within: screen, edge: .right, by: -300).width == 1)
    try expect(adjusted(button, within: screen, edge: .left, by: 2).width == 92)
    try expect(adjusted(button, within: screen, edge: .bottom, by: 3).height == 43)
}

func preferButtonOverCorroboratedLabel() throws {
    let label = CGRect(x: 108, y: 138, width: 43, height: 18)
    let choices = [Candidate(label, .text, 0.65), Candidate(label, .group, 0.73),
                   Candidate(button, .control, 0.97), Candidate(card, .shape, 0.86)]
    for initial in [Array(choices.prefix(2)), Array(choices.suffix(2)), choices] {
        var selection = Selection()
        selection.update(at: point, in: screen, candidates: initial)
        selection.update(at: point, in: screen, candidates: choices)
        try expect(selection.current?.rect == button)
        selection.cycle(-1)
        try expect(selection.current?.rect == label)
        selection.cycle(1)
        selection.cycle(1)
        try expect(selection.current?.rect == card)
    }
}

func rejectInvalidGeometry() throws {
    var selection = Selection()
    let broken = [Candidate(button, .group, .infinity),
                  Candidate(CGRect(x: 180, y: 170, width: -90, height: -40), .shape, 0.94)]
    selection.update(at: point, in: screen, candidates: broken)
    try expect(selection.chain.isEmpty)
}

func preserveFineSelectionInTextEditor() throws {
    var selection = Selection()
    let line = CGRect(x: 90, y: 135, width: 190, height: 20)
    let choices = [Candidate(card, .group, 0.69), Candidate(line, .text, 0.65)]
    selection.update(at: point, in: screen, candidates: choices)
    try expect(selection.current?.rect == line)
}
