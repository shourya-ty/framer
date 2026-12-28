import Foundation

struct AssessmentBudget {
    var baseInterval = 1.0
    private(set) var cost = 0.0
    var interval: Double { max(baseInterval, min(4, 2.5 * cost)) }
    var crops: Int { cost > 0.55 ? 1 : cost > 0.28 ? 2 : CandidateSearch.maximumCrops }

    mutating func completed(in seconds: Double) {
        cost = cost == 0 ? seconds : 0.65 * cost + 0.35 * seconds
    }
}

struct OpportunityFilter {
    private var previous: [Opportunity] = []
    private(set) var choices: [Opportunity] = []
    private var challenger: UUID?
    private var tick = 0

    mutating func update(_ next: [Opportunity]) {
        tick += 1
        var matched: [Opportunity] = []
        for var choice in next.prefix(3) {
            let eligible = previous.filter { prior in
                prior.technique == choice.technique && !matched.contains { $0.id == prior.id }
            }
            if let prior = eligible
                .max(by: { $0.rect.iou(choice.rect) < $1.rect.iou(choice.rect) }),
               prior.rect.iou(choice.rect) > 0.58 {
                choice.id = prior.id
                if !tick.isMultiple(of: 3), let visible = choices.first(where: { $0.id == choice.id }),
                   visible.rect.iou(choice.rect) > 0.87 {
                    // Keep geometry and its actual thumbnail together for small jitter.
                    choice = Opportunity(id: visible.id, proposal: visible.proposal, preview: visible.preview,
                                         assessment: visible.assessment, gain: choice.gain)
                }
            }
            matched.append(choice)
        }
        let confirmed = matched.filter { candidate in previous.contains { $0.id == candidate.id } }
        previous = matched
        var ordered = choices.compactMap { old in confirmed.first { $0.id == old.id } }
        for candidate in confirmed where !ordered.contains(where: { $0.id == candidate.id }) {
            ordered.append(candidate)
        }
        if let first = confirmed.first, let incumbent = ordered.first,
           first.id != incumbent.id, first.gain > incumbent.gain + 0.06 {
            if challenger == first.id {
                ordered.removeAll { $0.id == first.id }
                ordered.insert(first, at: 0)
                challenger = nil
            } else { challenger = first.id }
        } else { challenger = nil }
        choices = ordered
    }
}
