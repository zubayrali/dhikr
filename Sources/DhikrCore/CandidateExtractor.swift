import Foundation

/// One alignment hypothesis: a library form matching transcript text at [start, end).
/// Evidence only — extraction never commits or consumes; the decoder adjudicates.
public struct MatchCandidate: Equatable, Sendable {
    public let start: Int      // UTF-16 offset in compact transcript
    public let end: Int        // exclusive
    public let dhikrId: String
    public let form: String    // the compact form that aligned (for variant diagnostics)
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

    public var length: Int { end - start }
}

/// Stage 1 of free-form detection: unified multi-needle candidate extraction.
///
/// Every library form is aligned at every transcript position within its
/// length-aware budget; positions where alignment cost exceeds budget are
/// abandoned early. Nothing is consumed — overlapping and contradictory
/// candidates coexist as evidence for the global decoder.
///
/// Performance contract (spec §4): UTF-16 scalars, zero-allocation DP over
/// preallocated scratch rows, early-abandon inside alignment, bigram-pruned
/// needle selection. Runs off-main; a 400-char segment against ~100 forms
/// completes in single-digit milliseconds.
public final class CandidateExtractor: Sendable {

    struct Needle: Sendable {
        let scalars: [UInt16]
        let dhikrId: String
        let form: String
        let budget: Int
    }

    /// Free-form minimum compact length (spec §4): shorter phrases are too
    /// ambiguous for closed-set detection and excluded entirely.
    public static let minimumFormLength = 7

    let needles: [Needle]
    /// first-bigram (both UTF-16 units packed) → needle indices starting with it.
    private let firstBigramIndex: [UInt32: [Int]]
    /// exact early-prefix bigrams after the needle start → needle indices. These
    /// are recall seeds for a blurred or dropped initial short word (e.g. حسبي);
    /// alignment still starts at the true needle start and pays for every missing
    /// prefix character.
    private let shiftedPrefixBigramIndex: [UInt32: [Int]]
    /// Maximum prefix characters that may be skipped by seeding. This is a
    /// pruning seed, not extra edit budget: alignment still starts at the true
    /// needle start and pays for every missing prefix character.
    private static let prefixSeedWindow = 4

    public init(adhkar: [Dhikr]) {
        var needles: [Needle] = []
        var firstIndex: [UInt32: [Int]] = [:]
        var shiftedIndex: [UInt32: [Int]] = [:]
        for dhikr in adhkar {
            var seen = Set<String>()
            for form in dhikr.compactForms {
                guard seen.insert(form).inserted else { continue }
                let scalars = Array(form.utf16)
                guard scalars.count >= CandidateExtractor.minimumFormLength else { continue }
                let budget = DhikrMatcher.maxDistance(forTargetLength: scalars.count)
                let needle = Needle(scalars: scalars, dhikrId: dhikr.id, form: form, budget: budget)
                if scalars.count >= 2 {
                    let firstKey = UInt32(scalars[0]) << 16 | UInt32(scalars[1])
                    firstIndex[firstKey, default: []].append(needles.count)
                    let lastSeedOffset = min(CandidateExtractor.prefixSeedWindow, scalars.count - 2)
                    for offset in 1...lastSeedOffset {
                        let key = UInt32(scalars[offset]) << 16 | UInt32(scalars[offset + 1])
                        shiftedIndex[key, default: []].append(needles.count)
                    }
                }
                needles.append(needle)
            }
        }
        self.needles = needles
        self.firstBigramIndex = firstIndex
        self.shiftedPrefixBigramIndex = shiftedIndex
    }

    /// Resolve needles seeded by a text bigram. First-bigram seeds tolerate one
    /// substitution as before. Shifted prefix seeds are exact-only: they exist to
    /// recover multi-character initial-word deletions, and blurring them too would
    /// align most needles at most positions for little recall gain. Resolution is
    /// memoized per distinct bigram, so repetitive recitation amortizes the scan.
    private func resolveNeedles(c0: UInt16, c1: UInt16) -> [Int] {
        var result: [Int] = []
        var seen = Set<Int>()
        let exactKey = UInt32(c0) << 16 | UInt32(c1)
        if let exact = firstBigramIndex[exactKey] {
            for i in exact where seen.insert(i).inserted { result.append(i) }
        }
        if let shiftedExact = shiftedPrefixBigramIndex[exactKey] {
            for i in shiftedExact where seen.insert(i).inserted { result.append(i) }
        }
        for (key, indices) in firstBigramIndex {
            let k0 = UInt16(truncatingIfNeeded: key >> 16)
            let k1 = UInt16(truncatingIfNeeded: key & 0xFFFF)
            let mismatches = (k0 == c0 ? 0 : 1) + (k1 == c1 ? 0 : 1)
            guard mismatches == 1 else { continue }
            for i in indices where seen.insert(i).inserted { result.append(i) }
        }
        return result
    }

    /// Cheap fixed-start prefix screen for long needles. Bigram seeds are
    /// deliberately permissive; without this screen a common internal bigram such
    /// as له can make every position pay for a 90-column alignment. The screen is
    /// generous enough to admit a dropped short opening word or a couple of
    /// transcription errors, while rejecting incidental prose.
    private static let longNeedlePrefixScreenLength = 28
    private static let prefixScreenCharacters = 10
    private static let prefixScreenBudget = 4

    private static func passesPrefixScreen(text: [UInt16], textStart: Int, needle: Needle) -> Bool {
        guard needle.scalars.count >= longNeedlePrefixScreenLength else { return true }
        let length = min(prefixScreenCharacters, needle.scalars.count)
        let remaining = text.count - textStart
        let windowLen = min(remaining, length + prefixScreenBudget + 1)
        guard length >= 6, windowLen >= 6 else { return false }
        let needlePrefix = Array(needle.scalars.prefix(length))
        var scratch = [Int](repeating: 0, count: 2 * (length + 1))
        return alignAtStart(
            text: text,
            textStart: textStart,
            windowLen: windowLen,
            needle: needlePrefix,
            budget: prefixScreenBudget,
            scratch: &scratch,
            cols: length + 1
        ) != nil
    }

    /// Extract every within-budget alignment of any library form at any position.
    public func extract(compactTranscript text: [UInt16]) -> [MatchCandidate] {
        let n = text.count
        guard n > 0, !needles.isEmpty else { return [] }

        let maxNeedle = needles.map(\.scalars.count).max() ?? 0
        let rows = 2
        let cols = maxNeedle + 1
        // scratch rows reused across all positions and needles — zero allocation
        // inside the scan loop
        var scratch = [Int](repeating: 0, count: rows * cols)

        var candidates: [MatchCandidate] = []
        var bigramMemo: [UInt32: [Int]] = [:]
        for p in 0..<n {
            guard p + 1 < text.count else { break }
            let key = UInt32(text[p]) << 16 | UInt32(text[p + 1])
            let indices: [Int]
            if let memo = bigramMemo[key] {
                indices = memo
            } else {
                let resolved = resolveNeedles(c0: text[p], c1: text[p + 1])
                bigramMemo[key] = resolved
                indices = resolved
            }
            for ni in indices {
                let needle = needles[ni]
                let m = needle.scalars.count
                let budget = needle.budget
                let remaining = n - p
                if remaining < m - budget { continue }
                guard CandidateExtractor.passesPrefixScreen(text: text, textStart: p, needle: needle) else { continue }
                let windowLen = min(remaining, m + budget + 1)
                if let (dist, consumed) = CandidateExtractor.alignAtStart(
                    text: text, textStart: p, windowLen: windowLen,
                    needle: needle.scalars, budget: budget,
                    scratch: &scratch, cols: cols
                ), dist <= budget {
                    candidates.append(MatchCandidate(
                        start: p,
                        end: p + consumed,
                        dhikrId: needle.dhikrId,
                        form: needle.form,
                        dist: dist,
                        sim: 1.0 - Double(dist) / Double(m)
                    ))
                }
            }
        }
        return candidates
    }

    public struct FrontierHypothesis: Equatable, Sendable {
        public let start: Int
        public let end: Int
        public let dhikrId: String
        public let form: String
        public let prefixLength: Int
        public let dist: Int
        public let sim: Double

        public init(start: Int, end: Int, dhikrId: String, form: String, prefixLength: Int, dist: Int, sim: Double) {
            self.start = start
            self.end = end
            self.dhikrId = dhikrId
            self.form = form
            self.prefixLength = prefixLength
            self.dist = dist
            self.sim = sim
        }
    }

    public func extractFrontierPrefixes(
        compactTranscript text: [UInt16],
        minimumFormLength: Int = 28,
        minimumSimilarity: Double = 0.82
    ) -> [FrontierHypothesis] {
        let n = text.count
        guard n > 0, !needles.isEmpty else { return [] }
        var hypotheses: [FrontierHypothesis] = []
        var bigramMemo: [UInt32: [Int]] = [:]
        for p in 0..<max(0, n - 1) {
            let remaining = n - p
            let key = UInt32(text[p]) << 16 | UInt32(text[p + 1])
            let indices: [Int]
            if let memo = bigramMemo[key] {
                indices = memo
            } else {
                let resolved = resolveNeedles(c0: text[p], c1: text[p + 1])
                bigramMemo[key] = resolved
                indices = resolved
            }
            for ni in indices {
                let needle = needles[ni]
                let m = needle.scalars.count
                guard m >= minimumFormLength, remaining < m else { continue }
                let minimumEvidence = max(18, Int((Double(m) * 0.35).rounded(.up)))
                guard remaining >= minimumEvidence else { continue }
                let prefixLength = remaining
                let standardBudget = DhikrMatcher.maxDistance(forTargetLength: prefixLength)
                let similarityBudget = max(2, Int((Double(prefixLength) * (1.0 - minimumSimilarity)).rounded(.down)))
                let budget = min(standardBudget, similarityBudget)
                let prefix = Array(needle.scalars.prefix(prefixLength))
                let dist = CandidateExtractor.alignWhole(
                    text: text,
                    textStart: p,
                    textLength: remaining,
                    needle: prefix
                )
                guard dist <= budget else { continue }
                hypotheses.append(FrontierHypothesis(
                    start: p,
                    end: n,
                    dhikrId: needle.dhikrId,
                    form: needle.form,
                    prefixLength: prefixLength,
                    dist: dist,
                    sim: 1.0 - Double(dist) / Double(prefixLength)
                ))
            }
        }
        return hypotheses
    }

    static func alignWhole(text: [UInt16], textStart: Int, textLength: Int, needle: [UInt16]) -> Int {
        let m = needle.count
        guard textLength > 0 else { return m }
        guard m > 0 else { return textLength }
        var prev = [Int](0...m)
        var cur = [Int](repeating: 0, count: m + 1)
        for i in 1...textLength {
            cur[0] = i
            for j in 1...m {
                let cost = text[textStart + i - 1] == needle[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &cur)
        }
        return prev[m]
    }

    /// Fixed-start, free-end edit alignment over UTF-16 with early abandonment.
    /// Same recurrence and semantics as DhikrMatcher.alignAtStart (the guided-mode
    /// oracle), plus: if an entire DP row exceeds budget the alignment dies —
    /// cost can never decrease by more than matches allow, so no within-budget
    /// end position exists beyond that point.
    /// Returns (best distance, consumed window length), ties toward shorter consumption.
    static func alignAtStart(
        text: [UInt16], textStart: Int, windowLen: Int,
        needle: [UInt16], budget: Int,
        scratch: inout [Int], cols: Int
    ) -> (dist: Int, consumed: Int)? {
        let m = needle.count
        guard windowLen > 0, m > 0 else { return nil }

        // row 0: aligning needle prefix to empty text = j deletions
        for j in 0...m { scratch[j] = j }
        var best = (dist: m, end: 0)
        var prevOff = 0
        var curOff = cols

        for i in 1...windowLen {
            scratch[curOff] = i  // empty needle to text prefix = i insertions
            var rowMin = Int.max
            for j in 1...m {
                let cost = text[textStart + i - 1] == needle[j - 1] ? 0 : 1
                let deletion = scratch[prevOff + j] + 1     // prev row: skip text char
                let insertion = scratch[curOff + j - 1] + 1 // cur row: skip needle char
                let subst = scratch[prevOff + j - 1] + cost
                let v = deletion < insertion ? (deletion < subst ? deletion : subst)
                                             : (insertion < subst ? insertion : subst)
                scratch[curOff + j] = v
                if v < rowMin { rowMin = v }
            }
            if scratch[curOff + m] < best.dist {
                best = (scratch[curOff + m], i)
            }
            swap(&prevOff, &curOff)
            if rowMin > budget { return best.dist <= budget ? (best.dist, best.end) : nil }
        }
        return (best.dist, best.end)
    }
}

/// Suffix verification (spec §4): an extension form beats its prefix only if the
/// needle region BEYOND the prefix independently aligns within the suffix's own
/// length-aware budget. Without this, extension forms steal characters from the
/// next dhikr even on clean transcripts (verified: dist=3 theft at zero noise).
public enum SuffixVerifier {

    /// A prefix relationship between two compact forms of DIFFERENT adhkar:
    /// `prefix` is a proper string prefix of `extension`. Derived from the
    /// library, never hand-authored.
    public struct PrefixRelation: Sendable {
        public let prefixForm: String
        public let extensionForm: String
        public let extensionDhikrId: String
    }

    /// All cross-dhikr proper-prefix relations among the library's compact forms.
    /// Same-dhikr relations (salawat variants) need no verification: attribution
    /// is identical either way.
    public static func relations(adhkar: [Dhikr]) -> [PrefixRelation] {
        var forms: [(form: String, dhikrId: String)] = []
        for dhikr in adhkar {
            for form in dhikr.compactForms where form.count >= CandidateExtractor.minimumFormLength {
                forms.append((form, dhikr.id))
            }
        }
        var result: [PrefixRelation] = []
        var seen = Set<String>()
        for ext in forms {
            for pre in forms where pre.dhikrId != ext.dhikrId {
                guard pre.form.count < ext.form.count, ext.form.hasPrefix(pre.form) else { continue }
                let key = pre.form + "|" + ext.form
                guard seen.insert(key).inserted else { continue }
                result.append(PrefixRelation(
                    prefixForm: pre.form, extensionForm: ext.form, extensionDhikrId: ext.dhikrId))
            }
        }
        return result
    }

    /// Drop extension-form candidates whose suffix does not independently align.
    /// When verification fails the prefix candidate (exact or near) survives and
    /// the match is attributed to the shorter dhikr — session-level hysteresis
    /// then absorbs genuine blurred recitation into an open extension block.
    public static func filter(
        candidates: [MatchCandidate],
        transcript text: [UInt16],
        relations: [PrefixRelation]
    ) -> [MatchCandidate] {
        guard !relations.isEmpty else { return candidates }
        // extension form → suffix scalars keyed by the prefix it extends
        var suffixes: [String: [(prefixLen: Int, suffix: [UInt16], budget: Int)]] = [:]
        for rel in relations {
            let preLen = rel.prefixForm.count
            let suffix = String(rel.extensionForm.dropFirst(preLen))
            let scalars = Array(suffix.utf16)
            suffixes[rel.extensionForm, default: []].append((
                prefixLen: preLen,
                suffix: scalars,
                budget: DhikrMatcher.maxDistance(forTargetLength: scalars.count)
            ))
        }

        return candidates.filter { candidate in
            guard let checks = suffixes[candidate.form], candidate.dhikrId != "" else { return true }
            for check in checks {
                // The suffix region begins roughly where the prefix ended. The
                // prefix's own alignment length is unknown here (the extension
                // alignment consumed both), and ASR deletions/insertions in the
                // prefix shift the boundary in either direction — allow symmetric
                // slack bounded by the prefix's edit tolerance.
                let suffixStart = candidate.start + check.prefixLen
                let m = check.suffix.count
                let budget = check.budget
                let prefixSlack = min(3, max(2, DhikrMatcher.maxDistance(forTargetLength: check.prefixLen) + 1))
                let minStart = max(candidate.start + 1, suffixStart - prefixSlack)
                let maxStart = min(text.count - 1, suffixStart + prefixSlack)
                guard minStart <= maxStart else { return false }
                var verified = false
                for s in minStart...maxStart {
                    let remaining = text.count - s
                    if remaining < m - budget { break }
                    let windowLen = min(remaining, m + budget + 1)
                    var scratch = [Int](repeating: 0, count: 2 * (m + 1))
                    if let (dist, _) = CandidateExtractor.alignAtStart(
                        text: text, textStart: s, windowLen: windowLen,
                        needle: check.suffix, budget: budget,
                        scratch: &scratch, cols: m + 1
                    ), dist <= budget {
                        verified = true
                        break
                    }
                }
                if !verified { return false }
            }
            return true
        }
    }
}
