import Foundation

/// One committed interval along the winning decode path.
public struct DecodedInterval: Equatable, Sendable {
    public let start: Int
    public let end: Int
    public let dhikrId: String
    public let form: String
    public let dist: Int
    public let sim: Double

    public init(start: Int, end: Int, dhikrId: String, form: String, dist: Int, sim: Double) {
        self.start = start
        self.end = end
        self.dhikrId = dhikrId
        self.form = form
        self.dist = dist
        self.sim = sim
    }
}

/// Tunable decode parameters, pinned against the harness corpora (spec §4) —
/// never guessed-and-shipped. Exposed for harness tuning experiments.
public struct DecodeParams: Equatable, Sendable {
    /// Per-character bonus for covered text — reframed gap penalty. Maximizing
    /// Σ len×sim − gapPenalty×uncovered ≡ Σ len×(sim+gapPenalty) + const, so this
    /// single parameter both rewards coverage and punishes fragmented interpretation.
    public var gapPenalty: Double
    /// Cost of changing dhikr between consecutive intervals — switch hysteresis.
    public var switchPenalty: Double
    /// Cost per interval — prefers one long compound over covering fragments
    /// (Bukhari compound counts 10, not 20).
    public var fragmentPenalty: Double

    public init(gapPenalty: Double = 0.3, switchPenalty: Double = 3.0, fragmentPenalty: Double = 0.5) {
        self.gapPenalty = gapPenalty
        self.switchPenalty = switchPenalty
        self.fragmentPenalty = fragmentPenalty
    }

    public static let `default` = DecodeParams()
}

/// Stage 2 of free-form detection: global decode via weighted interval scheduling.
///
/// Greedy per-position commit is dead (spec §2): a committed weak match consumes
/// text out from under stronger overlapping interpretations. Here all candidates
/// compete before anything commits. The winning path maximizes
///
///     Σ len×(sim + gapPenalty) − switchPenalty×(dhikr changes) − fragmentPenalty×intervals
///
/// over non-overlapping candidate sequences. Ties break toward fewer switches,
/// then earlier start — deterministic always. Straddles solve themselves:
/// attribution is per-position along the winning path.
///
/// Candidate counts per segment are small (dozens), so the DP is O(n²) —
/// auditable over clever. Correctness is pinned against the guided-mode matcher
/// as oracle on single-dhikr input (spec risk register).
public enum FreeformDecoder {

    public static func decode(
        candidates input: [MatchCandidate],
        params: DecodeParams = .default
    ) -> [DecodedInterval] {
        guard !input.isEmpty else { return [] }

        // Sort by start, then end, dedupe exact duplicates.
        let candidates = input.sorted {
            ($0.start, $0.end, $0.dhikrId, $0.form) < ($1.start, $1.end, $1.dhikrId, $1.form)
        }

        struct State {
            var score: Double
            var switches: Int
            var firstStart: Int
            var parent: Int?  // index of preceding candidate in the path
        }

        func weight(_ c: MatchCandidate) -> Double {
            Double(c.length) * (c.sim + params.gapPenalty) - params.fragmentPenalty
        }

        var states = [State](repeating: State(score: -.infinity, switches: 0, firstStart: .max, parent: nil), count: candidates.count)

        func better(_ a: State, _ b: State) -> Bool {
            // higher score, then fewer switches, then earlier start
            if abs(a.score - b.score) > 1e-9 { return a.score > b.score }
            if a.switches != b.switches { return a.switches < b.switches }
            return a.firstStart < b.firstStart
        }

        for i in 0..<candidates.count {
            let c = candidates[i]
            // Option 1: path starts here
            var bestState = State(score: weight(c), switches: 0, firstStart: c.start, parent: nil)
            // Option 2: extend the best compatible earlier path
            for j in 0..<i {
                let pj = candidates[j]
                guard pj.end <= c.start else { continue }
                guard states[j].score > -.infinity else { continue }
                let isSwitch = pj.dhikrId != c.dhikrId
                let candidate = State(
                    score: states[j].score + weight(c) - (isSwitch ? params.switchPenalty : 0),
                    switches: states[j].switches + (isSwitch ? 1 : 0),
                    firstStart: states[j].firstStart,
                    parent: j
                )
                if better(candidate, bestState) { bestState = candidate }
            }
            states[i] = bestState
        }

        // winning path = best final state
        var bestIndex: Int?
        for i in 0..<candidates.count {
            guard states[i].score > 0 else { continue }
            if bestIndex == nil || better(states[i], states[bestIndex!]) { bestIndex = i }
        }
        guard var cursor = bestIndex else { return [] }

        var path: [DecodedInterval] = []
        while true {
            let c = candidates[cursor]
            path.append(DecodedInterval(
                start: c.start, end: c.end, dhikrId: c.dhikrId,
                form: c.form, dist: c.dist, sim: c.sim
            ))
            guard let parent = states[cursor].parent else { break }
            cursor = parent
        }
        return path.reversed()
    }
}
