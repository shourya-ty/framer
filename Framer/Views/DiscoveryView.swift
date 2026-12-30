import SwiftUI

struct CoachMessage: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let principle: String
    let positive: Bool

    var canExplain: Bool { !detail.isEmpty || !principle.isEmpty }

    init?(_ value: PhotoAssessment, angle: Double?, misses: Int) {
        guard value.verdict != .uncertain, value.placement == nil || misses == 0 else { return nil }
        let action = RecommendationEngine().coaching(value, stableAngle: angle)
        positive = value.verdict == .strong
        if let action {
            if value.action == nil {
                title = "Level the horizontal edges."
                detail = action
                principle = "The horizontal edges show a steady tilt. Leveling them can make the frame feel steadier."
            } else {
                title = action == "Leave a little room at the subject’s edge." ? "Give the subject more room." : action
                detail = value.why
                principle = value.strength?.technique.why ?? ""
            }
        } else if value.verdict == .strong {
            title = "Strong shot"
            detail = value.explanation
            principle = value.why
        } else {
            // A promising verdict alone doesn't justify an interruption.
            guard let strength = value.strength, !strength.technique.placementOnly,
                  !value.explanation.isEmpty, !value.why.isEmpty else { return nil }
            title = value.explanation
            detail = value.why
            principle = ""
        }
    }
}

struct CoachVerdict: View {
    let model: CameraViewModel
    @State private var explanation: CoachMessage?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var message: CoachMessage? {
        guard let value = model.verdict else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        if model.testing && StudioFixture.name == "coach" {
            let box = CGRect(x: 0.63, y: 0.48, width: 0.36, height: 0.32)
            let subject = CompositionScorer().measure(box, kind: .salient, confidence: 0.95)
            var evidence = value.metrics
            evidence.subjectContrast = 0.25
            evidence.subjectEnergy = 0.5
            evidence.backgroundEdges = 0.1
            let sample = PhotoAssessment(metrics: evidence, subjects: [subject], learned: nil, evidence: [])
            return CoachMessage(sample, angle: nil, misses: 0)
        }
        if model.testing && StudioFixture.name == "strong" {
            var evidence = value.metrics
            evidence.balance = 0.95
            return CoachMessage(PhotoAssessment(metrics: evidence, subjects: [],
                learned: AestheticSignal(overall: 0.7, utility: false), evidence: value.observations), angle: nil, misses: 0)
        }
        #endif
        return CoachMessage(value, angle: model.level, misses: model.tracker.misses)
    }

    var body: some View {
        let cue = message
        ZStack {
            if let cue {
                Button { explanation = cue } label: {
                    HStack(spacing: Studio.gap) {
                        if cue.positive { Image(systemName: "checkmark").foregroundStyle(Color.signal) }
                        Text(cue.title).font(Studio.cue).lineLimit(2).minimumScaleFactor(0.78)
                        if cue.canExplain { Image(systemName: "info.circle").foregroundStyle(Color.quiet) }
                    }
                    .frame(minHeight: Studio.touch)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(cue.canExplain)
                .accessibilityHint(cue.canExplain ? "Why this works" : "")
                .accessibilityRemoveTraits(cue.canExplain ? [] : .isButton)
                .id(cue.title)
            } else if model.tracker.locked {
                Text(model.tracker.misses > 0 ? "Finding subject…" : "Subject locked")
            }
        }
        .animation(Studio.motion(reduced), value: cue?.title)
        .onChange(of: explanation?.id) { model.explaining = explanation != nil }
        .onDisappear { model.explaining = false }
        .sheet(item: $explanation) { saved in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(saved.title).font(.title2.weight(.semibold))
                        if !saved.detail.isEmpty { Text(saved.detail) }
                        if !saved.principle.isEmpty && saved.principle != saved.detail {
                            Text(saved.principle).foregroundStyle(Color.quiet)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(22)
                }
                .multilineTextAlignment(.leading).font(.body).foregroundStyle(.primary)
                .navigationTitle("Why this works").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { explanation = nil } }
            }.presentationDetents([.medium, .large])
        }
    }
}
