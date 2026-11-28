import Foundation

/// Bounded evidence retention for ephemeral open-set discoveries.
///
/// The miner deliberately throws away rolling-buffer text after birth; this
/// value type keeps just enough aligned occurrence evidence for an ephemeral
/// needle to self-correct without ever writing to the user library. It is pure
/// logic: no audio, UI, persistence, or CoreML dependencies.
public struct DiscoveryConsensus: Sendable {

    private struct Sample: Equatable, Sendable {
        var spaced: String
        var compact: String
        var trailingGap: String?
    }

    private struct Entry: Sendable {
        var currentArabic: String
        var samples: [Sample]
        var samplesSinceRevision: Int
        var locked: Bool
        var converged: Bool
    }

    public struct Snapshot: Equatable, Sendable {
        public let locked: Bool
        public let converged: Bool
        public let samples: [String]

        public init(locked: Bool, converged: Bool, samples: [String]) {
            self.locked = locked
            self.converged = converged
            self.samples = samples
        }
    }

    public let maxSamples: Int
    private var entries: [String: Entry] = [:]

    public init(maxSamples: Int = 16) {
        self.maxSamples = max(1, maxSamples)
    }

    public mutating func seed(id: String, arabic: String, occurrenceTexts: [String]) {
        let normalizedArabic = ArabicNormalize.normalize(arabic)
        let samples = occurrenceTexts
            .map { makeSample($0, trailingGap: nil, currentCompactLength: ArabicNormalize.compact(normalizedArabic).count) }
            .filter { !$0.spaced.isEmpty }
        entries[id] = Entry(
            currentArabic: normalizedArabic,
            samples: Array(samples.suffix(maxSamples)),
            samplesSinceRevision: 0,
            locked: false,
            converged: false
        )
    }

    public mutating func recordOccurrence(id: String, matchedText: String, trailingGap: String?) {
        guard var entry = entries[id] else { return }
        let currentLength = ArabicNormalize.compact(entry.currentArabic).count
        let sample = makeSample(matchedText, trailingGap: trailingGap, currentCompactLength: currentLength)
        guard !sample.spaced.isEmpty else { return }
        entry.samples.append(sample)
        if entry.samples.count > maxSamples {
            entry.samples.removeFirst(entry.samples.count - maxSamples)
        }
        entry.samplesSinceRevision += 1
        entries[id] = entry
    }

    public func snapshot(for id: String) -> Snapshot? {
        guard let entry = entries[id] else { return nil }
        return Snapshot(
            locked: entry.locked,
            converged: entry.converged,
            samples: entry.samples.map(\.spaced)
        )
    }

    /// Restore consensus control state after a session reload. This is not a
    /// fresh seed: explicit user locks and convergence decisions must survive
    /// End → Resume exactly as auditory evidence does.
    public mutating func restore(id: String, arabic: String, samples: [String], locked: Bool, converged: Bool) {
        seed(id: id, arabic: arabic, occurrenceTexts: samples.isEmpty ? [arabic] : samples)
        guard var entry = entries[id] else { return }
        entry.locked = locked
        entry.converged = converged
        entries[id] = entry
    }

    public mutating func lock(id: String, arabic: String) {
        guard var entry = entries[id] else { return }
        entry.currentArabic = ArabicNormalize.normalize(arabic)
        entry.locked = true
        entries[id] = entry
    }

    public mutating func remove(id: String) {
        entries.removeValue(forKey: id)
    }

    public mutating func mergeSamples(from sourceId: String, into targetId: String, incomingTexts: [String]) {
        guard sourceId != targetId, var target = entries[targetId] else {
            entries.removeValue(forKey: sourceId)
            return
        }

        var added = 0
        if let source = entries[sourceId] {
            target.samples.append(contentsOf: source.samples)
            added += source.samples.count
        }
        let currentLength = ArabicNormalize.compact(target.currentArabic).count
        for text in incomingTexts {
            let sample = makeSample(text, trailingGap: nil, currentCompactLength: currentLength)
            guard !sample.spaced.isEmpty else { continue }
            target.samples.append(sample)
            added += 1
        }
        if target.samples.count > maxSamples {
            target.samples.removeFirst(target.samples.count - maxSamples)
        }
        target.samplesSinceRevision += added
        if !target.locked { target.converged = false }
        entries[targetId] = target
        entries.removeValue(forKey: sourceId)
    }

    /// Propose a stable in-place refinement for an ephemeral needle. Returning
    /// a string means the caller may replace the ephemeral dhikr's Arabic while
    /// preserving its id, blocks, counts, and milestone memory. Returning nil
    /// means either evidence is insufficient, the needle has converged, or the
    /// user has locked it by editing it explicitly.
    public mutating func proposedRefinement(
        for id: String,
        knownLibraryCompactForms: [String],
        config: RepetitionMiner.Config = .default
    ) -> String? {
        guard var entry = entries[id], !entry.locked else { return nil }

        let tailExtension = consistentTrailingGapExtension(for: entry, config: config)
        var effectiveSamples = entry.samples
        if let tailExtension {
            effectiveSamples = entry.samples.map { sample in
                Sample(
                    spaced: sample.spaced + " " + tailExtension,
                    compact: ArabicNormalize.compact(sample.spaced + " " + tailExtension),
                    trailingGap: sample.trailingGap
                )
            }
        } else {
            if entry.converged { return nil }
            if entry.samples.count >= 10 {
                let recent = entry.samples.suffix(6)
                let averageSimilarity = recent.reduce(0.0) {
                    $0 + similarity($1.compact, ArabicNormalize.compact(entry.currentArabic))
                } / Double(recent.count)
                if averageSimilarity >= 0.90 {
                    entry.converged = true
                    entries[id] = entry
                    return nil
                }
            }
        }

        let minimumSamples = tailExtension == nil ? 4 : 3
        guard entry.samples.count >= minimumSamples,
              entry.samplesSinceRevision >= 2 || (tailExtension != nil && entry.samples.count >= 3) else { return nil }

        guard let proposed = consensusPhrase(for: effectiveSamples),
              proposed != entry.currentArabic else { return nil }

        let proposedCompact = ArabicNormalize.compact(proposed)
        let currentCompact = ArabicNormalize.compact(entry.currentArabic)
        let proposedScalars = Array(proposedCompact.utf16)
        guard proposedCompact != currentCompact,
              proposedScalars.count >= config.minCompactLength,
              Set(proposedScalars).count >= config.minDistinctCharacters,
              !RepetitionMiner.isSelfHarmonic(proposedScalars, config: config),
              !RepetitionMiner.isKnownTemplate(proposedScalars, knownCompactForms: knownLibraryCompactForms, config: config) else { return nil }

        if !passesAntiOscillationHysteresis(proposed: proposed, current: entry.currentArabic, samples: effectiveSamples) {
            return nil
        }

        entry.currentArabic = proposed
        entry.samplesSinceRevision = 0
        if tailExtension != nil {
            for index in entry.samples.indices {
                entry.samples[index].trailingGap = nil
            }
        }
        entries[id] = entry
        return proposed
    }

    /// Ephemeral-vs-ephemeral merge predicate. It is deliberately stricter than
    /// same-needle fuzzy matching: near-equal full strings merge, while
    /// containment must stop on whole-word boundaries so distinct adhkar that
    /// merely share a liturgical prefix do not collapse into one another.
    public static func shouldAutoMerge(candidateArabic: String, into existingArabic: String) -> Bool {
        let candidateWords = ArabicNormalize.normalize(candidateArabic).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let existingWords = ArabicNormalize.normalize(existingArabic).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let candidateCompact = candidateWords.joined()
        let existingCompact = existingWords.joined()
        guard !candidateCompact.isEmpty, !existingCompact.isEmpty else { return false }

        let shorterIsCandidate = candidateCompact.count <= existingCompact.count
        let shorterCompact = shorterIsCandidate ? candidateCompact : existingCompact
        let longerCompact = shorterIsCandidate ? existingCompact : candidateCompact
        let longerWords = shorterIsCandidate ? existingWords : candidateWords
        guard !longerCompact.isEmpty else { return false }

        let ratio = Double(shorterCompact.count) / Double(longerCompact.count)
        guard ratio >= 0.72 else { return false }

        let shorterScalars = Array(shorterCompact.utf16)
        let longerScalars = Array(longerCompact.utf16)
        let fullSim = 1.0 - Double(RepetitionMiner.editDistance(shorterScalars, longerScalars)) / Double(longerScalars.count)
        if fullSim >= 0.72,
           !hasSemanticSingleWordSubstitution(candidateWords, existingWords) { return true }

        let tolerance = max(4, shorterCompact.count / 3)
        let doubled = longerWords + longerWords
        var bestDistance = Int.max
        for start in 0..<longerWords.count {
            for wordCount in 1...longerWords.count {
                let spanWords = Array(doubled[start..<(start + wordCount)])
                let spanCompact = spanWords.joined()
                guard abs(spanCompact.count - shorterCompact.count) <= tolerance else { continue }
                bestDistance = min(
                    bestDistance,
                    RepetitionMiner.editDistance(shorterScalars, Array(spanCompact.utf16))
                )
            }
        }
        guard bestDistance != Int.max else { return false }
        let containmentSim = 1.0 - Double(bestDistance) / Double(shorterCompact.count)
        return containmentSim >= 0.86
    }

    /// A single low-similarity content-word substitution can carry all of the
    /// raw edit distance while changing the supplication's meaning (for example
    /// الجنة versus الهدى). ASR blur usually affects short clitics or isolated
    /// characters; do not collapse distinct final objects merely because they
    /// share a long liturgical prefix.
    private static func hasSemanticSingleWordSubstitution(_ lhs: [String], _ rhs: [String]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        let differing = lhs.indices.filter { lhs[$0] != rhs[$0] }
        guard differing.count == 1, let index = differing.first else { return false }
        let a = ArabicNormalize.compact(lhs[index])
        let b = ArabicNormalize.compact(rhs[index])
        guard a.count >= 4, b.count >= 4 else { return false }
        let dist = RepetitionMiner.editDistance(Array(a.utf16), Array(b.utf16))
        let sim = 1.0 - Double(dist) / Double(max(a.count, b.count))
        return sim < 0.70
    }

    private func makeSample(_ text: String, trailingGap: String?, currentCompactLength: Int) -> Sample {
        let spaced = ArabicNormalize.normalize(text)
        let normalizedGap = trailingGap.map { ArabicNormalize.normalize($0) }.flatMap { gap -> String? in
            guard !gap.isEmpty else { return nil }
            let compactGap = ArabicNormalize.compact(gap)
            // Recitation is continuous: the substrate after a match includes both
            // a dropped tail and the start of the next repetition. Retain only the
            // immediate next word; multi-word tails still surface one word at a time
            // through subsequent consensus revisions, while next-repetition leakage
            // is rejected as inconsistent.
            let firstWord = gap.split(whereSeparator: { $0 == " " }).first.map(String.init) ?? gap
            guard ArabicNormalize.compact(firstWord).count <= max(8, currentCompactLength / 2) else { return nil }
            return firstWord
        }
        return Sample(spaced: spaced, compact: ArabicNormalize.compact(spaced), trailingGap: normalizedGap)
    }

    private func consistentTrailingGapExtension(for entry: Entry, config: RepetitionMiner.Config) -> String? {
        let gaps = entry.samples.compactMap(\.trailingGap).filter { !$0.isEmpty }
        guard gaps.count >= 3, Double(gaps.count) / Double(max(1, entry.samples.count)) >= 0.50,
              let tailMedoid = medoidString(gaps) else { return nil }

        let matching = gaps.filter { similarity($0, tailMedoid) >= 0.85 }
        guard Double(matching.count) / Double(gaps.count) >= 0.60 else { return nil }

        let tailCompact = ArabicNormalize.compact(tailMedoid)
        let currentCompact = ArabicNormalize.compact(entry.currentArabic)
        guard tailCompact.count >= 2, !currentCompact.isEmpty else { return nil }
        var openings = [tailCompact]
        if let first = tailCompact.first, first == "و" || first == "ف" {
            let stripped = String(tailCompact.dropFirst())
            if !stripped.isEmpty { openings.append(stripped) }
        }
        // A trailing gap is evidence for a dropped tail, never for the opening
        // of the next repetition. Glued واستغفر/فاستغفر rotation fragments must
        // not recreate A+prefix(A) through consensus after the miner rejected it.
        for opening in openings where fuzzyPrefix(opening, of: currentCompact, config: config) {
            return nil
        }
        return tailMedoid
    }

    private func fuzzyPrefix(_ needle: String, of text: String, config: RepetitionMiner.Config) -> Bool {
        let needleScalars = Array(needle.utf16)
        let textScalars = Array(text.utf16)
        guard !needleScalars.isEmpty, !textScalars.isEmpty else { return false }
        let budget = DhikrMatcher.maxDistance(
            forTargetLength: needleScalars.count,
            baseSimilarity: config.discoveryBaseSimilarity
        )
        var scratch = [Int](repeating: 0, count: 2 * (needleScalars.count + 1))
        let windowLen = min(textScalars.count, needleScalars.count + budget + 1)
        guard windowLen > 0,
              let (dist, consumed) = CandidateExtractor.alignAtStart(
                  text: textScalars,
                  textStart: 0,
                  windowLen: windowLen,
                  needle: needleScalars,
                  budget: budget,
                  scratch: &scratch,
                  cols: needleScalars.count + 1
              ) else { return false }
        return dist <= budget && abs(consumed - needleScalars.count) <= max(1, budget)
    }

    private func consensusPhrase(for samples: [Sample]) -> String? {
        let usable = samples.filter { !$0.spaced.isEmpty }
        guard !usable.isEmpty else { return nil }
        let tokenized = usable.map { $0.spaced.split(whereSeparator: { $0.isWhitespace }).map(String.init) }
        guard tokenized.allSatisfy({ !$0.isEmpty }) else { return medoidString(usable.map(\.spaced)) }

        var countStats: [Int: (count: Int, latest: Int)] = [:]
        for (index, words) in tokenized.enumerated() {
            let current = countStats[words.count] ?? (0, index)
            countStats[words.count] = (current.count + 1, max(current.latest, index))
        }
        let modalCount = countStats.max { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count < rhs.value.count }
            if lhs.key != rhs.key { return lhs.key < rhs.key }
            return lhs.value.latest < rhs.value.latest
        }?.key

        if let modalCount,
           let modalStats = countStats[modalCount],
           Double(modalStats.count) / Double(usable.count) >= 0.50 {
            let modalSamples = tokenized.filter { $0.count == modalCount }
            var words: [String] = []
            words.reserveCapacity(modalCount)
            for position in 0..<modalCount {
                var votes: [String: (count: Int, latest: Int)] = [:]
                for (index, sampleWords) in modalSamples.enumerated() {
                    let word = sampleWords[position]
                    let current = votes[word] ?? (0, index)
                    votes[word] = (current.count + 1, max(current.latest, index))
                }
                guard var winner = votes.max(by: { lhs, rhs in
                    if lhs.value.count != rhs.value.count { return lhs.value.count < rhs.value.count }
                    return lhs.value.latest < rhs.value.latest
                })?.key else { continue }

                if position == 0,
                   winner.count > 1,
                   winner.first == "و" || winner.first == "ف" {
                    let stem = String(winner.dropFirst())
                    if votes[stem] != nil,
                       let winnerVotes = votes[winner],
                       Double(winnerVotes.count) / Double(modalStats.count) < 0.75 {
                        winner = stem
                    }
                }
                words.append(winner)
            }
            if !words.isEmpty { return words.joined(separator: " ") }
        }

        return medoidString(usable.map(\.spaced))
    }

    private func medoidString(_ values: [String]) -> String? {
        let usable = values.filter { !$0.isEmpty }
        guard !usable.isEmpty else { return nil }
        let compacts = usable.map { Array(ArabicNormalize.compact($0).utf16) }
        let lengths = compacts.map(\.count).sorted()
        let medianLength: Double
        if lengths.count % 2 == 1 {
            medianLength = Double(lengths[lengths.count / 2])
        } else {
            medianLength = Double(lengths[lengths.count / 2 - 1] + lengths[lengths.count / 2]) / 2.0
        }

        var bestIndex = 0
        var bestDistanceSum = Int.max
        for i in usable.indices {
            var sum = 0
            for j in usable.indices where j != i {
                sum += RepetitionMiner.editDistance(compacts[i], compacts[j])
            }
            let replace: Bool
            if sum != bestDistanceSum {
                replace = sum < bestDistanceSum
            } else {
                let currentLengthDelta = abs(Double(compacts[i].count) - medianLength)
                let bestLengthDelta = abs(Double(compacts[bestIndex].count) - medianLength)
                if abs(currentLengthDelta - bestLengthDelta) > 1e-9 {
                    replace = currentLengthDelta < bestLengthDelta
                } else {
                    replace = i > bestIndex
                }
            }
            if replace {
                bestIndex = i
                bestDistanceSum = sum
            }
        }
        return usable[bestIndex]
    }

    private func passesAntiOscillationHysteresis(proposed: String, current: String, samples: [Sample]) -> Bool {
        let proposedCompact = ArabicNormalize.compact(proposed)
        let currentCompact = ArabicNormalize.compact(current)
        let proposedScalars = Array(proposedCompact.utf16)
        let currentScalars = Array(currentCompact.utf16)
        var proposedSum = 0
        var currentSum = 0
        var proposedExact = 0
        var currentExact = 0
        for sample in samples {
            let sampleScalars = Array(sample.compact.utf16)
            proposedSum += RepetitionMiner.editDistance(proposedScalars, sampleScalars)
            currentSum += RepetitionMiner.editDistance(currentScalars, sampleScalars)
            if sample.compact == proposedCompact { proposedExact += 1 }
            if sample.compact == currentCompact { currentExact += 1 }
        }
        if proposedSum + 2 <= currentSum { return true }
        if proposedExact >= currentExact + 2 && proposedSum < currentSum { return true }
        return isOnlySpuriousLeadingConjunctionDrop(proposed: proposed, current: current, samples: samples)
    }

    private func isOnlySpuriousLeadingConjunctionDrop(proposed: String, current: String, samples: [Sample]) -> Bool {
        let proposedCompact = ArabicNormalize.compact(proposed)
        let currentCompact = ArabicNormalize.compact(current)
        guard let first = currentCompact.first, first == "و" || first == "ف",
              String(currentCompact.dropFirst()) == proposedCompact else { return false }
        let proposedFirstWord = ArabicNormalize.normalize(proposed).split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
        guard let proposedFirstWord else { return false }
        let bareSamples = samples.filter { sample in
            sample.spaced.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) == proposedFirstWord
        }
        return bareSamples.count >= 2
    }

    private func similarity(_ lhs: String, _ rhs: String) -> Double {
        let lhsCompact = ArabicNormalize.compact(lhs)
        let rhsCompact = ArabicNormalize.compact(rhs)
        let lhsScalars = Array(lhsCompact.utf16)
        let rhsScalars = Array(rhsCompact.utf16)
        let denominator = max(1, max(lhsScalars.count, rhsScalars.count))
        return 1.0 - Double(RepetitionMiner.editDistance(lhsScalars, rhsScalars)) / Double(denominator)
    }
}
