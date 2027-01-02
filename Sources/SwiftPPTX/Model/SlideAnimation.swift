import SwiftOfficeCore
import SwiftOfficeRender

/// One effect of the animation pane: what happens to a shape, and when.
///
/// Saving keeps the animations of a file, so this is for reading only.
public struct SlideAnimation: Sendable, Hashable, Codable {
    /// What starts an effect.
    public enum Trigger: String, Sendable, Hashable, Codable, CaseIterable {
        case onClick
        /// At the same time as the effect before it.
        case withPrevious
        /// When the effect before it has ended.
        case afterPrevious
    }

    public let effect: AnimationEffect
    public let trigger: Trigger
    /// The number of clicks on the slide before the effect starts. Effects that a click on one shape starts count its clicks.
    public let click: Int
    /// The shape that changes, by its number in the file. `Slide.element(withShapeID:)` finds it. `nil` for effects without one.
    public let shapeID: Int?
    /// The shape that has to be clicked, if it is not the slide.
    public let triggerShapeID: Int?
    /// The paragraphs that change, counted from 0, or `nil` for the whole shape.
    public let paragraphs: ClosedRange<Int>?
    /// How long the effect takes once. `nil` if it goes on, or takes as long as a sound or video.
    public let durationMilliseconds: Int?
    public let delayMilliseconds: Int
}

/// The kind of an animation, as PowerPoint numbers them.
public struct AnimationEffect: Sendable, Hashable, Codable {
    public enum Category: String, Sendable, Hashable, Codable, CaseIterable {
        case entrance = "entr"
        case emphasis = "emph"
        case exit
        case motionPath = "path"
        /// An action of an embedded object.
        case verb
        /// Starts, pauses or stops a sound or video.
        case media = "mediacall"
    }

    public let category: Category
    /// The number of the effect in its category. Entrance 1 is Appear, 2 is Fly In and 10 is Fade.
    public let presetID: Int?
    /// A variant of the effect, such as the side from which a shape flies in.
    public let presetSubtype: Int?
    /// For `motionPath`, in fractions of the slide: `M 0 0 L 0.25 0` moves a quarter of its width to the right.
    public let motionPath: String?
}

extension Slide {
    /// The animations of the slide in the order of the animation pane.
    public var animations: [SlideAnimation] {
        let first = timing?.firstChild(localName: "tnLst")?.firstChild(localName: "par")
        guard let root = first?.firstChild(localName: "cTn") else { return [] }
        var reader = SlideAnimationReader()
        for sequence in root.timeNodes where sequence.localName == "seq" {
            guard let node = sequence.firstChild(localName: "cTn") else { continue }
            reader.startSequence(node)
            reader.read(node, depth: 0)
        }
        return reader.animations
    }

    /// The SmartArt objects of the slide from back to front, also those in groups.
    public var smartArt: [SmartArtDiagram] {
        func find(in elements: [PageElement]) -> [SmartArtDiagram] {
            elements.flatMap { element -> [SmartArtDiagram] in
                switch element {
                case .preserved(let preserved): preserved.smartArt.map { [$0] } ?? []
                case .group(let group): find(in: group.elements)
                default: []
                }
            }
        }
        return find(in: elements)
    }

    /// The element with a number of `SlideAnimation`, also inside groups.
    public func element(withShapeID id: Int) -> PageElement? {
        func find(in elements: [PageElement]) -> PageElement? {
            for element in elements {
                if element.shapeID.flatMap({ Int(exactly: $0) }) == id { return element }
                if case .group(let group) = element, let found = find(in: group.elements) { return found }
            }
            return nil
        }
        return find(in: elements)
    }

    private var timing: XMLElement? {
        preservedSlideNodes.lazy.compactMap { node in
            node.localName == "timing" ? node : node.firstChild(localName: "Choice")?.firstChild(localName: "timing")
        }.first
    }

    /// The numbers of the shapes that animations need.
    var animatedShapeIDs: Set<UInt32> {
        func visit(_ node: XMLElement, into ids: inout Set<UInt32>) {
            if node.localName == "spTgt", let id = node.attribute(localName: "spid").flatMap(UInt32.init) { ids.insert(id) }
            for child in node.elementChildren { visit(child, into: &ids) }
        }
        var ids: Set<UInt32> = []
        for node in preservedSlideNodes where node.localName == "timing" || node.localName == "AlternateContent" { visit(node, into: &ids) }
        return ids
    }

    /// Notes on each shape that it was read from this slide.
    mutating func markElements() {
        let own = sourceIdentity
        func mark(_ elements: inout [PageElement]) {
            for index in elements.indices {
                elements[index].sourceSlide = own
                if case .group(var group) = elements[index] {
                    mark(&group.elements)
                    elements[index] = .group(group)
                }
            }
        }
        mark(&elements)
    }

    /// The slide with one owner for each number that animations use. Copies of a shape, and shapes of other slides, get new numbers
    /// when they are saved, so that the animations stay with the shape that they were made for.
    func withUniqueAnimatedShapes(original: Slide?) -> Slide {
        let ids = animatedShapeIDs
        guard !ids.isEmpty else { return self }
        // Of the copies of a shape of this slide, the one that is still as it was read owns the number, otherwise the first one with the
        // same name, or the first one. Others took the number with them from another slide.
        var owners: [UInt32: Int] = [:], ranks: [UInt32: Int] = [:], place = 0
        func choose(_ elements: [PageElement]) {
            for element in elements {
                if let id = element.shapeID, ids.contains(id), element.sourceSlide == sourceIdentity {
                    let read = Int(exactly: id).flatMap { original?.element(withShapeID: $0) }
                    let rank = read == element ? 3 : read?.name == element.name ? 2 : 1
                    if rank > ranks[id] ?? 0 { (owners[id], ranks[id]) = (place, rank) }
                }
                place += 1
                if case .group(let group) = element { choose(group.elements) }
            }
        }
        choose(elements)
        place = 0
        func renumber(_ elements: inout [PageElement]) {
            for index in elements.indices {
                var taken = Set(owners.keys)
                if let id = elements[index].shapeID, ids.contains(id), owners[id] != place {
                    elements[index].shapeID = nil
                    taken.insert(id)
                }
                if elements[index].shapeID == nil, case .preserved(var preserved) = elements[index] {
                    preserved.xml.removeShapeIDs(taken)
                    elements[index] = .preserved(preserved)
                }
                place += 1
                if case .group(var group) = elements[index] {
                    renumber(&group.elements)
                    elements[index] = .group(group)
                }
            }
        }
        var result = self
        renumber(&result.elements)
        return result
    }
}

private struct SlideAnimationReader {
    private(set) var animations: [SlideAnimation] = []
    private var click = 0
    private var triggerShapeID: Int?

    mutating func startSequence(_ node: XMLElement) {
        click = 0
        // The main sequence waits for clicks on the slide, the others for clicks on a shape.
        triggerShapeID = node.attribute(localName: "nodeType") == "mainSeq" ? nil
            : node.firstChild(localName: "stCondLst")?.children(localName: "cond").lazy.compactMap { $0.target?.shapeID }.first
    }

    mutating func read(_ node: XMLElement, depth: Int) {
        guard depth < 64 else { return }
        if let category = node.attribute(localName: "presetClass").flatMap(AnimationEffect.Category.init) {
            append(node, category: category)
            return
        }
        for child in node.timeNodes {
            if let inner = child.firstChild(localName: "cTn") { read(inner, depth: depth + 1) }
        }
    }

    private mutating func append(_ node: XMLElement, category: AnimationEffect.Category) {
        func number(_ name: String) -> Int? { node.attribute(localName: name).flatMap(Int.init) }
        let trigger: SlideAnimation.Trigger = switch node.attribute(localName: "nodeType") ?? "" {
        case "withEffect", "withGroup": .withPrevious
        case "afterEffect", "afterGroup": .afterPrevious
        default: .onClick
        }
        if trigger == .onClick { click += 1 }
        let behaviors = node.behaviors(depth: 0), target = behaviors.lazy.compactMap(\.target).first { $0.shapeID != nil }
        let path = behaviors.first { $0.localName == "animMotion" }?.attribute(localName: "path")
        animations.append(SlideAnimation(
            effect: AnimationEffect(
                category: category, presetID: number("presetID"), presetSubtype: number("presetSubtype"), motionPath: path
            ),
            trigger: trigger, click: click, shapeID: target?.shapeID, triggerShapeID: triggerShapeID, paragraphs: target?.paragraphs,
            durationMilliseconds: Self.duration(of: node, behaviors: behaviors), delayMilliseconds: node.delay ?? 0
        ))
    }

    /// The time until the last part has ended.
    private static func duration(of node: XMLElement, behaviors: [XMLElement]) -> Int? {
        if let own = node.attribute(localName: "dur") { return Int(own) }
        var end = 0
        for behavior in behaviors {
            // A change at once has one millisecond in files.
            guard behavior.localName != "set" else { continue }
            guard let inner = behavior.commonNode, let text = inner.attribute(localName: "dur") else { continue }
            guard let length = Int(text), length >= 0, let delay = inner.delay, delay >= 0 else { return nil }
            end = max(end, min(length, 1_000_000_000) + min(delay, 1_000_000_000))
        }
        return end
    }
}

private extension XMLElement {
    /// Shapes without a number get a new one when they are saved.
    mutating func removeShapeIDs(_ ids: Set<UInt32>) {
        if localName == "cNvPr", let id = attribute(localName: "id").flatMap(UInt32.init), ids.contains(id) {
            attributes.removeAll { $0.localName == "id" }
        }
        mapElements { $0.removeShapeIDs(ids) }
    }

    /// The nodes below a time node. Newer effects stand in alternatives.
    var timeNodes: [XMLElement] {
        (firstChild(localName: "childTnLst")?.elementChildren ?? []).flatMap { child in
            child.localName == "AlternateContent" ? child.firstChild(localName: "Choice")?.elementChildren ?? [] : [child]
        }
    }

    /// The single changes that make up an effect, such as `p:anim`.
    func behaviors(depth: Int) -> [XMLElement] {
        guard depth < 64 else { return [] }
        return timeNodes.flatMap { child -> [XMLElement] in
            if let inner = child.firstChild(localName: "cTn") { return inner.behaviors(depth: depth + 1) }
            return [child]
        }
    }

    /// The time node of a change.
    var commonNode: XMLElement? { behavior?.firstChild(localName: "cTn") }

    private var behavior: XMLElement? { firstChild(localName: "cBhvr") ?? firstChild(localName: "cMediaNode") }

    /// What a change or a condition is about.
    var target: XMLElement? { (behavior ?? self).firstChild(localName: "tgtEl")?.firstChild(localName: "spTgt") }

    var shapeID: Int? { attribute(localName: "spid").flatMap(Int.init) }

    var paragraphs: ClosedRange<Int>? {
        guard let range = firstChild(localName: "txEl")?.firstChild(localName: "pRg"),
              let start = range.attribute(localName: "st").flatMap(Int.init), let end = range.attribute(localName: "end").flatMap(Int.init),
              start >= 0, start <= end else { return nil }
        return start...end
    }

    /// `nil` for a start that waits for something else.
    var delay: Int? {
        guard let condition = firstChild(localName: "stCondLst")?.firstChild(localName: "cond") else { return 0 }
        return Int(condition.attribute(localName: "delay") ?? "0")
    }
}
