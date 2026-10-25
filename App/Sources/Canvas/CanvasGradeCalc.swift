import Foundation

/// Works out a course grade the way Canvas does for "current" grades: only graded, counted work is included, groups
/// can be weighted (and are re-scaled to the groups that have graded work), and "drop lowest/highest" rules apply.
/// What-if scores replace or add to the real ones so a student can see the effect of a score before they get it.
enum CanvasGradeCalc {
    struct GroupResult: Identifiable, Hashable {
        var id: Int
        var name: String
        var weight: Double
        var earned: Double
        var possible: Double
        var counted: Int
        var percent: Double? { possible > 0 ? earned / possible * 100 : nil }
    }

    struct Result: Hashable {
        var percent: Double?
        var groups: [GroupResult]
    }

    private struct Entry { var id: Int; var score: Double; var possible: Double }

    private static func entries(in group: CanvasAssignmentGroup, whatIf: [Int: Double]) -> [Entry] {
        (group.assignments ?? []).compactMap { a in
            guard a.published != false, a.omitFromFinalGrade != true, a.submission?.excused != true, a.gradingType != "not_graded",
                  let possible = a.pointsPossible else { return nil }
            if let hypothetical = whatIf[a.id.value] { return Entry(id: a.id.value, score: hypothetical, possible: possible) }
            guard let score = a.submission?.score, (a.submission?.workflowState ?? "graded") == "graded" || a.submission?.gradedAt != nil else { return nil }
            return Entry(id: a.id.value, score: score, possible: possible)
        }
    }

    static func compute(groups: [CanvasAssignmentGroup], weighted: Bool, whatIf: [Int: Double] = [:]) -> Result {
        var results: [GroupResult] = []
        for group in groups.sorted(by: { ($0.position ?? 0) < ($1.position ?? 0) }) {
            var list = entries(in: group, whatIf: whatIf)
            let never = Set((group.rules?.neverDrop ?? []).map(\.value))
            func ratio(_ e: Entry) -> Double { e.possible > 0 ? e.score / e.possible : 0 }
            if let lowest = group.rules?.dropLowest, lowest > 0, list.count > lowest {
                var droppable = list.filter { !never.contains($0.id) }.sorted { ratio($0) < ratio($1) }
                droppable = Array(droppable.prefix(lowest))
                let ids = Set(droppable.map(\.id))
                list.removeAll { ids.contains($0.id) }
            }
            if let highest = group.rules?.dropHighest, highest > 0, list.count > highest {
                var droppable = list.filter { !never.contains($0.id) }.sorted { ratio($0) > ratio($1) }
                droppable = Array(droppable.prefix(highest))
                let ids = Set(droppable.map(\.id))
                list.removeAll { ids.contains($0.id) }
            }
            results.append(GroupResult(id: group.id.value, name: group.name ?? "Group", weight: group.groupWeight ?? 0,
                                       earned: list.reduce(0) { $0 + $1.score }, possible: list.reduce(0) { $0 + $1.possible }, counted: list.count))
        }
        let percent: Double?
        if weighted {
            let live = results.filter { $0.possible > 0 }
            let totalWeight = live.reduce(0) { $0 + $1.weight }
            if totalWeight > 0 { percent = live.reduce(0) { $0 + ($1.percent ?? 0) * $1.weight } / totalWeight }
            else if !live.isEmpty { percent = live.reduce(0) { $0 + ($1.percent ?? 0) } / Double(live.count) }
            else { percent = nil }
        } else {
            let possible = results.reduce(0) { $0 + $1.possible }
            percent = possible > 0 ? results.reduce(0) { $0 + $1.earned } / possible * 100 : nil
        }
        return Result(percent: percent, groups: results)
    }

    /// The score (in points) one assignment needs for the whole course to reach `target` percent, or nil when
    /// it can't be reached with a score up to double the assignment's points.
    static func needed(target: Double, assignment: Int, groups: [CanvasAssignmentGroup], weighted: Bool, whatIf: [Int: Double]) -> Double? {
        guard let possible = groups.flatMap({ $0.assignments ?? [] }).first(where: { $0.id.value == assignment })?.pointsPossible, possible > 0 else { return nil }
        func grade(_ score: Double) -> Double {
            var scenario = whatIf; scenario[assignment] = score
            return compute(groups: groups, weighted: weighted, whatIf: scenario).percent ?? 0
        }
        if grade(0) >= target { return 0 }
        guard grade(possible * 2) >= target else { return nil }
        var low = 0.0, high = possible * 2
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if grade(mid) >= target { high = mid } else { low = mid }
        }
        return (high * 100).rounded(.up) / 100
    }

    /// A common US scale, shown as approximate: schools set their own.
    static func letter(_ percent: Double) -> String {
        switch percent {
        case 93...: "A"
        case 90..<93: "A-"
        case 87..<90: "B+"
        case 83..<87: "B"
        case 80..<83: "B-"
        case 77..<80: "C+"
        case 73..<77: "C"
        case 70..<73: "C-"
        case 67..<70: "D+"
        case 63..<67: "D"
        case 60..<63: "D-"
        default: "F"
        }
    }

    static func percentText(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f%%", value)
    }
}
