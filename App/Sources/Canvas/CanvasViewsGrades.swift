import SwiftUI

struct CanvasGradeRing: View {
    let percent: Double?
    var size: CGFloat = 54
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: size * 0.12)
            Circle().trim(from: 0, to: CGFloat(min(max((percent ?? 0) / 100, 0), 1)))
                .stroke(CanvasFormat.gradeColor(percent), style: StrokeStyle(lineWidth: size * 0.12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(percent.map { String(format: "%.0f", $0) } ?? "—").font(.system(size: size * 0.3, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .frame(width: size, height: size)
    }
}

struct CanvasSparkline: View {
    let values: [Double]
    var tint: Color = WDStyle.accent
    var body: some View {
        GeometryReader { proxy in
            if values.count > 1, let low = values.min(), let high = values.max() {
                let span = max(high - low, 1)
                Path { path in
                    for (index, value) in values.enumerated() {
                        let point = CGPoint(x: proxy.size.width * CGFloat(index) / CGFloat(values.count - 1),
                                            y: proxy.size.height * (1 - CGFloat((value - low) / span)))
                        index == 0 ? path.move(to: point) : path.addLine(to: point)
                    }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            } else {
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
        }
    }
}

// MARK: - One class: breakdown and what-if

struct CanvasCourseGrades: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @State private var whatIf: [Int: String] = [:]
    @State private var target = "90"
    @State private var targetAssignment: Int?

    private var data: CanvasCourseData { store.detail(courseId) }
    private var course: CanvasCourse? { store.course(courseId) }
    private var weighted: Bool { course?.applyAssignmentGroupWeights ?? data.assignmentGroups.contains { ($0.groupWeight ?? 0) > 0 } }
    private var overrides: [Int: Double] { whatIf.compactMapValues { Double($0.replacingOccurrences(of: ",", with: ".")) } }

    var body: some View {
        let groups = data.assignmentGroups
        let actual = CanvasGradeCalc.compute(groups: groups, weighted: weighted)
        let projected = CanvasGradeCalc.compute(groups: groups, weighted: weighted, whatIf: overrides)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    CanvasGradeRing(percent: course?.currentScore ?? actual.percent, size: 72)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Current grade").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                        Text(CanvasGradeCalc.percentText(course?.currentScore ?? actual.percent)).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                        if let grade = course?.currentGrade { Text("Canvas shows: " + grade).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary) }
                    }
                    Spacer(minLength: 8)
                    if !overrides.isEmpty {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("With your what-ifs").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                            Text(CanvasGradeCalc.percentText(projected.percent)).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(CanvasFormat.gradeColor(projected.percent))
                            if let p = projected.percent { Text("≈ " + CanvasGradeCalc.letter(p) + " (typical scale)").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary) }
                        }
                        WDButton(title: "Reset", symbol: "arrow.counterclockwise", id: "canvas-whatif-reset") { whatIf.removeAll() }
                    }
                }
                .padding(12).background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                let history = store.history(for: courseId)
                if history.count > 1 {
                    CanvasSectionTitle(text: "Grade over time")
                    CanvasSparkline(values: history.map(\.score), tint: CanvasFormat.color(for: courseId)).frame(height: 44)
                        .padding(10).background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                CanvasLoadingNote(phase: data.phase(.groupsOfAssignments), empty: "This class has no graded work yet.", isEmpty: groups.isEmpty)

                if !groups.isEmpty {
                    CanvasSectionTitle(text: weighted ? "Weighted by group" : "Points")
                    ForEach(actual.groups) { result in
                        WDCard {
                            HStack {
                                Text(result.name).font(.system(size: 13, weight: .semibold))
                                if weighted && result.weight > 0 { WDBadge(text: CanvasStore.number(result.weight) + "%") }
                                Spacer()
                                Text(CanvasGradeCalc.percentText(result.percent)).font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(CanvasFormat.gradeColor(result.percent))
                                Text("\(CanvasStore.number(result.earned)) / \(CanvasStore.number(result.possible))").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).monospacedDigit()
                            }
                        }
                    }

                    CanvasSectionTitle(text: "What if…")
                    Text("Type a score on any assignment (graded or not) to see how the class grade would change.").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
                    targetPlanner(groups)
                    ForEach(groups.sorted(by: { ($0.position ?? 0) < ($1.position ?? 0) })) { group in
                        let rows = (group.assignments ?? []).filter { $0.published != false && $0.pointsPossible != nil && $0.omitFromFinalGrade != true }
                        if !rows.isEmpty {
                            Text(group.name ?? "Group").font(.system(size: 11, weight: .bold)).foregroundStyle(WDStyle.tertiary).padding(.top, 4)
                            ForEach(rows) { a in whatIfRow(a) }
                        }
                    }
                }
            }
            .padding(.bottom, 30)
        }
        .scrollIndicators(.never)
        .task { await data.load(.groupsOfAssignments) }
    }

    private func whatIfRow(_ a: CanvasAssignment) -> some View {
        HStack(spacing: 8) {
            Text(a.title).font(.system(size: 12.5)).lineLimit(1)
            Spacer(minLength: 6)
            if a.submission?.excused == true { WDBadge(text: "Excused") }
            else {
                if let score = a.submission?.score { Text(CanvasStore.number(score)).font(.system(size: 12)).foregroundStyle(WDStyle.secondary).monospacedDigit() }
                else { Text("—").foregroundStyle(WDStyle.tertiary) }
                Text("/ " + CanvasStore.number(a.pointsPossible ?? 0)).font(.system(size: 12)).foregroundStyle(WDStyle.tertiary).monospacedDigit()
                TextField("what if", text: Binding(get: { whatIf[a.id.value] ?? "" }, set: { whatIf[a.id.value] = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).font(.system(size: 12.5, design: .monospaced))
                    .frame(width: 66).padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityIdentifier("canvas-whatif-\(a.id.value)")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 3)
    }

    private func ungradedAssignments(_ groups: [CanvasAssignmentGroup]) -> [CanvasAssignment] {
        var list: [CanvasAssignment] = []
        for group in groups {
            for a in group.assignments ?? [] {
                if a.submission?.score != nil || a.published == false || a.submission?.excused == true { continue }
                if (a.pointsPossible ?? 0) <= 0 { continue }
                list.append(a)
            }
        }
        return list
    }

    private func targetPlanner(_ groups: [CanvasAssignmentGroup]) -> some View {
        let candidates = ungradedAssignments(groups)
        return WDCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("What do I need?").font(.system(size: 12.5, weight: .semibold))
                HStack(spacing: 8) {
                    Text("To finish with").font(.system(size: 12))
                    TextField("90", text: $target).textFieldStyle(.plain).frame(width: 40).multilineTextAlignment(.trailing)
                        .padding(.horizontal, 6).padding(.vertical, 3).background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityIdentifier("canvas-target")
                    Text("% I need on").font(.system(size: 12))
                    Picker("", selection: Binding(get: { targetAssignment ?? candidates.first?.id.value ?? 0 }, set: { targetAssignment = $0 })) {
                        ForEach(candidates) { Text($0.title).tag($0.id.value) }
                    }
                    .labelsHidden().frame(maxWidth: 220)
                }
                if let id = targetAssignment ?? candidates.first?.id.value, let goal = Double(target),
                   let a = candidates.first(where: { $0.id.value == id }) {
                    if let needed = CanvasGradeCalc.needed(target: goal, assignment: id, groups: groups, weighted: weighted, whatIf: overrides.filter { $0.key != id }) {
                        let pct = needed / (a.pointsPossible ?? 1) * 100
                        Text(needed == 0 ? "You're already there, even with a zero."
                             : "You need \(CanvasStore.number(needed)) of \(CanvasStore.number(a.pointsPossible ?? 0)) (\(String(format: "%.0f", pct))%).")
                            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(pct > 100 ? WDStyle.warn : WDStyle.good)
                    } else {
                        Text("That grade can't be reached with this assignment alone.").font(.system(size: 12.5)).foregroundStyle(WDStyle.warn)
                    }
                } else if candidates.isEmpty { Text("Everything is already graded.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
            }
        }
    }
}
