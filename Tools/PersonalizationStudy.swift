import Foundation
import ImageIO

private struct StudyCounts {
    var guide = 0, order = 0, star = 0, first = 0
    var ideas = Set<String>(), looks = Set<String>()
    var time = [Double]()
    var gain = 0.0, merit = 0.0
    var offers = 0, strips = 0
}

extension Analyze {
    // Synthetic choices only. No access to the app's store.
    private static func fixture(_ name: String) -> PhotographyProfile {
        var profile = PhotographyProfile()
        for i in 0..<12 {
            let warm = name == "Wide-Film" || (name == "Conflicting" && i.isMultiple(of: 2))
            var signal = PreferenceSignal(span: warm ? 1 : -1)
            let look: EditSuggestion.Goal = warm ? .film : .cinematic
            signal.edits = [TasteAxis.manual(.warmth): warm ? 1 : -1,
                            TasteAxis.manual(.contrast): warm ? -1 : 1]
            if name != "Conflicting" {
                signal.edits[TasteAxis.look(look)] = 1
                signal.edits[TasteAxis.amount(look)] = 0.65
            }
            if name != "Neutral" && (name != "Sparse" || i == 0) {
                profile.learn(signal, now: Double(i * 100))
            }
        }
        return profile
    }

    static func study(_ files: [URL], mode: String) throws {
        guard !files.isEmpty else { throw CocoaError(.fileReadInvalidFileName) }
        let sheets = mode == "--personalize"
        let directory = URL(fileURLWithPath: ".build/comparisons").appendingPathComponent(UUID().uuidString)
        if sheets {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            print("Comparison sheets in", directory.path)
        }
        let names = sheets ? ["Neutral", "Sparse", "Conflicting", "Wide-Film", "Close-Cinematic"]
                           : [mode == "--baseline-cost" ? "Neutral" : "Wide-Film"]
        let profiles = names.map(fixture)
        var totals = names.map { _ in StudyCounts() }
        var guideRejected = 0, editRejected = 0, matched = 0, alternatives = 0
        func order(_ report: EditReport) -> String {
            report.options.map { $0.goal.rawValue }.joined(separator: " / ")
        }
        for (index, file) in files.enumerated() {
            try autoreleasepool {
                let sample = try TestImage(url: file)
                let scene = sample.observation
                let layout = CompositionAnalyzer().analyze(scene, viewport: scene.imageSize)
                let subjects = SubjectTracker.candidates(layout.subjects)
                let input = try GuideSimulation(source: sample.image).view()
                guard let result = CandidateSearch().discover(image: input, subjects: subjects,
                    source: scene.imageSize, explore: true, budget: 4, optics: .preview, score: AestheticModel.score),
                    let src = CGImageSourceCreateWithURL(file as CFURL, nil), PhotoRenderer.supports(src)
                else { throw EditError.unsupported }
                let image = try PhotoRenderer.thumbnail(src, limit: 2048)
                let base = try StyleAdvisor.evaluate(image, intent: PhotoIntent(bias: StillMetadata(source: src).bias ?? 0))
                let choices = result.choices
                matched += 1
                if Set(choices.compactMap(PhotographyProfile.span)).count == 2 { alternatives += 1 }
                guideRejected += result.trace.rejected.count
                editRejected += base.rejected.count
                let source = try PhotoRenderer.resized(image, limit: 420)
                func first(_ report: EditReport) -> EditSuggestion? {
                    report.options.first { !$0.goal.corrective }
                }
                func rendered(_ report: EditReport) throws -> CGImage {
                    guard let idea = first(report) else { return source }
                    return try PhotoRenderer.render(source, recipe: idea.recipe)
                }
                func caption(_ item: Opportunity?) -> String {
                    guard let item else { return "No Guide offer" }
                    return item.intent + String(format: "\nPriority %.4f · %.0f%% of original area", item.gain, item.rect.area * 100)
                }
                for p in profiles.indices {
                    let profile = profiles[p]
                    let start = ProcessInfo.processInfo.systemUptime
                    let ranked = profile.guide(choices)
                    let report = profile.looks(base)
                    totals[p].time.append((ProcessInfo.processInfo.systemUptime - start) * 1e6)
                    let g = choices.first?.id != ranked.first?.id
                    let l = order(base) != order(report)
                    let star = base.recommendation?.goal != report.recommendation?.goal
                    let top = first(base)?.goal != first(report)?.goal
                    precondition(Set(ranked.map(\.id)) == Set(choices.map(\.id)))
                    precondition(Set(base.options.map(\.goal)) == Set(report.options.map(\.goal)))
                    if p < 3 && sheets { precondition(!g && !l && !star) }
                    if g { totals[p].guide += 1 }
                    if l { totals[p].order += 1 }
                    if star { totals[p].star += 1 }
                    if top { totals[p].first += 1 }
                    if let item = ranked.first {
                        totals[p].ideas.insert(item.idea?.rawValue ?? item.label)
                        totals[p].gain += item.gain
                        totals[p].offers += 1
                    }
                    if let idea = first(report) {
                        totals[p].looks.insert(idea.goal.rawValue)
                        totals[p].merit += report.merits[idea.goal, default: 0]
                        totals[p].strips += 1
                    }
                    if sheets && p >= 3 {
                        let status = "Guide \(g ? "changed" : "kept") · Looks \(l ? "changed" : "kept")"
                        let m = base.original.metrics
                        let evidence = String(format: "Contrast %.3f · chroma %.3f\n%d rejected plans · %d rejected edits",
                                              m.contrast, base.original.chroma, result.trace.rejected.count, base.rejected.count)
                        let info = String(format: "Span %+.2f · manual contrast %+.2f\nFirst look bonus %.3f",
                                          profile[TasteAxis.framing].influence, profile[TasteAxis.manual(.contrast)].influence,
                                          first(report).map(profile.bonus) ?? 0)
                        let detail = "\(status)\n\(info)\nStar \(report.recommendation?.goal.rawValue ?? "none")"
                        print(index + 1, names[p], status, order(base), "→", order(report))
                        var cells = [(source, "Original · \(index + 1)", evidence),
                                     (choices.first?.preview ?? source, "Baseline Guide", caption(choices.first)),
                                     (ranked.first?.preview ?? source, "Ranked Guide", caption(ranked.first)),
                                     (try rendered(base), "Baseline · first creative look", order(base) + "\nStar " + (base.recommendation?.goal.rawValue ?? "none")),
                                     (try rendered(report), "Ranked · first creative look", order(report)),
                                     (source, "Synthetic · " + names[p], detail)]
                        if l, let slot = base.options.indices.first(where: { base.options[$0].goal != report.options[$0].goal }) {
                            let before = base.options[slot], after = report.options[slot]
                            for (role, idea) in [("Before", before), ("After", after)] {
                                let text = String(format: "Scene merit %.4f · bonus %.4f\n", base.merits[idea.goal, default: 0],
                                                  role == "Before" ? 0 : profile.bonus(idea)) + idea.recipe.description
                                cells.append((try PhotoRenderer.render(source, recipe: idea.recipe),
                                              "\(role) · option \(slot + 1) · \(idea.goal.rawValue)", text))
                            }
                            cells.append((source, "Original", "All options remain available."))
                        }
                        try drawSheet(cells, to: directory.appendingPathComponent("\(index + 1)-\(names[p]).jpg"))
                    }
                }
            }
        }
        print("Inputs", matched, "competing spans", alternatives, "rejections", guideRejected, editRejected)
        for i in names.indices {
            let s = totals[i]
            print(names[i], "changed guide/order/first/star", s.guide, s.order, s.first, s.star,
                  "distinct ideas/looks", s.ideas.count, s.looks.count, "offers/strips", s.offers, s.strips,
                  "mean gain/merit", s.gain / Double(max(1, s.offers)), s.merit / Double(max(1, s.strips)),
                  "median us", s.time.sorted()[matched / 2], "profile bytes", try JSONEncoder().encode(profiles[i]).count)
        }
    }
}
