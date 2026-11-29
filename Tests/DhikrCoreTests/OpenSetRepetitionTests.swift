import XCTest
@testable import DhikrCore

/// Unit contracts for open-set repetition mining (spec §3). These tests use
/// synthetic normalized transcripts at the pure Swift seam — no audio, no Nawah.
final class OpenSetRepetitionTests: XCTestCase {

    // MARK: - RollingTranscriptBuffer

    func testBufferAppendsWordsAsCompactScalarsAndSnapsDisplayToWordBoundaries() {
        var buffer = RollingTranscriptBuffer()
        buffer.append(normalizedText: "رب زدني علما", at: 1.25)

        XCTAssertEqual(buffer.words.map(\.word), ["رب", "زدني", "علما"])
        XCTAssertEqual(String(decoding: buffer.scalars, as: UTF16.self), ArabicNormalize.compact("رب زدني علما"))
        XCTAssertEqual(buffer.words.map(\.time), [1.25, 1.25, 1.25])

        // A range starting inside زدني and ending inside علما must still display whole words.
        let start = buffer.words[1].compactStart + 1
        let end = buffer.words[2].compactEnd - 1
        XCTAssertEqual(buffer.displayText(compactRange: start..<end), "زدني علما")
    }

    func testBufferEvictsOldestWholeWordsAndRebasesOffsetsWhenCompactLimitIsExceeded() {
        var buffer = RollingTranscriptBuffer(maxCompactChars: 6, maxAgeSeconds: 100)
        buffer.append(normalizedText: "اا بب جج", at: 0)
        buffer.append(normalizedText: "دد هه", at: 1)

        XCTAssertEqual(buffer.words.map(\.word), ["جج", "دد", "هه"])
        XCTAssertEqual(buffer.words.first?.compactStart, 0)
        XCTAssertEqual(buffer.words.last?.compactEnd, buffer.compactCount)
        XCTAssertEqual(String(decoding: buffer.scalars, as: UTF16.self), "ججددهه")
    }

    func testBufferEvictsWordsOlderThanAgeBoundRelativeToNewestSegment() {
        var buffer = RollingTranscriptBuffer(maxCompactChars: 100, maxAgeSeconds: 10)
        buffer.append(normalizedText: "قديم جدا", at: 0)
        buffer.append(normalizedText: "جديد", at: 11.1)

        XCTAssertEqual(buffer.words.map(\.word), ["جديد"])
        XCTAssertEqual(buffer.words.first?.compactStart, 0)
    }

    func testDrainPrefixRemovesConsumedWholeWordsAndRebasesRemainingWindow() {
        var buffer = RollingTranscriptBuffer()
        buffer.append(normalizedText: "رب زدني علما رب زدني علما", at: 0)
        let consumed = buffer.words[2].compactEnd

        buffer.drainPrefix(upToCompactOffset: consumed)

        XCTAssertEqual(buffer.words.map(\.word), ["رب", "زدني", "علما"])
        XCTAssertEqual(buffer.words.first?.compactStart, 0)
        XCTAssertEqual(buffer.words.last?.compactEnd, buffer.compactCount)
        XCTAssertEqual(String(decoding: buffer.scalars, as: UTF16.self), ArabicNormalize.compact("رب زدني علما"))
    }

    // MARK: - FreeformSessionEngine open-set additions

    func testOpenDiscoveredBlockCommitsInitialCountAtomically() {
        let engine = FreeformSessionEngine(adhkar: [])
        engine.openDiscoveredBlock(dhikrId: "discovered-test", initialCount: 3)

        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.dhikrId, "discovered-test")
        XCTAssertEqual(engine.blocks.first?.count, 3)
        XCTAssertEqual(engine.activeBlock?.dhikrId, "discovered-test")
        XCTAssertEqual(engine.totalsByDhikr["discovered-test"], 3)
    }

    func testClearPendingDiscardsUncommittedColdStartEvidence() {
        let dhikr = Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33)
        let engine = FreeformSessionEngine(adhkar: [dhikr])
        let form = ArabicNormalize.compact(dhikr.arabic)
        let interval = DecodedInterval(start: 0, end: form.count, dhikrId: dhikr.id, form: form, dist: 0, sim: 1.0)

        engine.ingestFinal(intervals: [interval], at: 0)
        engine.clearPending()
        engine.ingestFinal(intervals: [interval], at: 1)

        XCTAssertTrue(engine.blocks.isEmpty, "after clearPending the second rep must restart, not complete, cold-start evidence")
    }

    func testUpdatePrefixRelationsEnablesHysteresisForMidSessionNeedles() {
        let atomic = Dhikr(id: "atomic", arabic: "سبحان الله", transliteration: "", defaultTarget: 33)
        let extensionDhikr = Dhikr(id: "extension", arabic: "سبحان الله وبحمده", transliteration: "", defaultTarget: 100)
        let engine = FreeformSessionEngine(adhkar: [extensionDhikr])

        engine.updatePrefixRelations(adhkar: [atomic, extensionDhikr])
        engine.openDiscoveredBlock(dhikrId: extensionDhikr.id, initialCount: 2)
        let form = ArabicNormalize.compact(atomic.arabic)
        engine.ingestFinal(intervals: [
            DecodedInterval(start: 0, end: form.count, dhikrId: atomic.id, form: form, dist: 1, sim: 0.8)
        ], at: 1)

        XCTAssertEqual(engine.blocks.count, 1)
        XCTAssertEqual(engine.blocks.first?.count, 3, "bare prefix must absorb into the updated extension relation")
    }

    func testMigrateBlockMovesCountsAndPreventsMilestoneRefire() {
        let engine = FreeformSessionEngine(adhkar: [])
        var milestones: [(String, Int)] = []
        engine.onMilestone = { milestones.append(($0, $1)) }

        engine.openDiscoveredBlock(dhikrId: "discovered-old", initialCount: 33)
        XCTAssertEqual(milestones.count, 1)
        XCTAssertEqual(milestones.first?.0, "discovered-old")
        XCTAssertEqual(milestones.first?.1, 33)

        engine.migrateBlock(from: "discovered-old", to: "saved-dhikr")
        XCTAssertEqual(engine.blocks.map(\.dhikrId), ["saved-dhikr"])
        XCTAssertEqual(engine.totalsByDhikr["saved-dhikr"], 33)
        XCTAssertNil(engine.totalsByDhikr["discovered-old"])

        XCTAssertTrue(engine.tap())
        XCTAssertEqual(engine.totalsByDhikr["saved-dhikr"], 34)
        XCTAssertEqual(milestones.filter { $0.1 == 33 }.count, 1, "the pre-migration 33 must not refire under the saved id")
    }

    // MARK: - RepetitionMiner

    private func makeBuffer(segments: [(String, TimeInterval)]) -> RollingTranscriptBuffer {
        var buffer = RollingTranscriptBuffer()
        for (text, time) in segments {
            buffer.append(normalizedText: ArabicNormalize.normalize(text), at: time)
        }
        return buffer
    }

    func testMinerCanonicalizesCyclicDiscoveryToSpeechOnsetOrKnownOpener() {
        var buffer = RollingTranscriptBuffer()
        buffer.append(
            normalizedText: ArabicNormalize.normalize("حزب الله ونعم الوكيل المولى ونعم النسير حسبي الله ونعم الوكيل نعم المولى ونعم النسير حسبي الله ونعم الوكيل"),
            at: 15,
            speechOnset: true
        )
        buffer.append(
            normalizedText: ArabicNormalize.normalize("نعم المولى ونعم النصير حسبي الله ونعم الوكيل نعم المولى ونعم النسير حسبي الله ونعم الوكيل نعم المولى ونعم النفير"),
            at: 25,
            speechOnset: false,
            continuesPreviousSegment: true
        )

        let pattern = RepetitionMiner.mine(
            buffer: buffer,
            knownCompactForms: [ArabicNormalize.compact("حسبي الله لا اله الا هو عليه توكلت وهو رب العرش العظيم")]
        )

        XCTAssertNotNil(pattern)
        XCTAssertTrue(
            pattern?.arabic.hasPrefix("حسبي") == true,
            "cyclic discovery labels must not start mid-loop; got \(pattern?.arabic ?? "nil")"
        )
    }

    func testMinerDiscoversExactShortRepeatedPhrase() {
        let phrase = "رب زدني علما"
        let text = Array(repeating: phrase, count: 3).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, phrase)
        XCTAssertEqual(pattern?.compact, ArabicNormalize.compact(phrase))
        XCTAssertEqual(pattern?.occurrences.count, 3)
        XCTAssertEqual(pattern?.consumedUpTo, pattern?.occurrences.last?.upperBound)
        XCTAssertTrue(pattern?.id.hasPrefix("discovered-") == true)
        XCTAssertGreaterThan(pattern?.averageSimilarity ?? 0, 0.99)
    }

    func testMinerDiscoversBlurredShortPhraseAndUsesMedoidConsensusLabel() {
        let exact = "رب زدني علما"
        let blurred = "ري زدني علما"  // one substitution in رب
        let text = [exact, blurred, exact].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.occurrences.count, 3)
        XCTAssertEqual(pattern?.arabic, exact, "the majority exact form must win the medoid label")
        XCTAssertLessThan(pattern?.averageSimilarity ?? 1, 1.0)
        XCTAssertGreaterThan(pattern?.averageSimilarity ?? 0, 0.9)
    }

    func testMinerToleratesSingleCharacterInsertionAndDeletionBlur() {
        let exact = "رب زدني علما"
        let insertion = "رب زدنيي علما"
        let deletion = "رب زدن علما"
        let text = [exact, deletion, exact, insertion].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.occurrences.count, 4)
        XCTAssertEqual(pattern?.arabic, exact)
    }

    func testMinerSuppressesCyclicRotationOfKnownLongForm() {
        let verse = "لا اله الا انت سبحانك اني كنت من الظالمين"
        let rotation = "اني كنت من الظالمين لا اله الا انت سبحانك"
        let text = [rotation, rotation, rotation].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(
            buffer: buffer,
            knownCompactForms: [ArabicNormalize.compact(verse)]
        )

        XCTAssertNil(pattern, "a boundary-induced cyclic rotation is the same repeated verse, not a new discovery")
    }

    func testMinerDiscoversLongVerseLengthPhraseAtTwoRepetitions() {
        let verse = "لا إله إلا أنت سبحانك إني كنت من الظالمين"
        XCTAssertGreaterThanOrEqual(ArabicNormalize.compact(verse).count, 24)
        let text = [verse, verse].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, ArabicNormalize.normalize(verse))
        XCTAssertEqual(pattern?.occurrences.count, 2)
    }

    func testMinerDiscoversBlurredLongVerseLengthPhrase() {
        let exact = "لا إله إلا أنت سبحانك إني كنت من الظالمين"
        let blurred = "لا إله إلا أنت سبحانك إني كنت من الظالمن"  // ي → ن substitution in the final word
        let text = [exact, blurred, exact].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.occurrences.count, 3)
        XCTAssertEqual(pattern?.arabic, ArabicNormalize.normalize(exact))
    }

    func testMinerDiscoversSingleRepPerSegmentAcrossFifteenSecondPauses() {
        let phrase = "رب زدني علما"
        let buffer = makeBuffer(segments: [
            (phrase, 0),
            (phrase, 1.5),
            (phrase, 3.0),
        ])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, phrase)
        XCTAssertEqual(pattern?.occurrences.count, 3)
    }

    func testMinerDiscoversSurahLengthPhraseAcrossForcedCapBoundary() {
        let phrase = "بسم الله الرحمن الرحيم قل هو الله أحد الله الصمد لم يلد ولم يولد ولم يكن له كفوا أحد"
        XCTAssertEqual(phrase.split(whereSeparator: { $0.isWhitespace }).count, 19)
        XCTAssertEqual(ArabicNormalize.compact(phrase).count, 66)
        var buffer = RollingTranscriptBuffer(maxCompactChars: 600, maxAgeSeconds: 120)
        buffer.append(normalizedText: ArabicNormalize.normalize(phrase), at: 14.5, speechOnset: true)
        buffer.append(normalizedText: ArabicNormalize.normalize(phrase), at: 27.3, speechOnset: false, continuesPreviousSegment: true)

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.compact, ArabicNormalize.compact(phrase))
        XCTAssertEqual(pattern?.occurrences.count, 2)
    }

    func testMinerDoesNotBridgeIndependentLongSegmentsBeyondTimeGap() {
        let phrase = "بسم الله الرحمن الرحيم قل هو الله أحد الله الصمد لم يلد ولم يولد ولم يكن له كفوا أحد"
        var buffer = RollingTranscriptBuffer(maxCompactChars: 600, maxAgeSeconds: 120)
        buffer.append(normalizedText: ArabicNormalize.normalize(phrase), at: 14.5, speechOnset: true)
        buffer.append(normalizedText: ArabicNormalize.normalize(phrase), at: 27.3, speechOnset: true)

        XCTAssertNil(
            RepetitionMiner.mine(buffer: buffer, knownCompactForms: []),
            "without an explicit forced-cap continuation bit, a >6s segment boundary remains a pause"
        )
    }

    func testAntiHarmonicFundamentalPhraseWinsOverDoubleLengthHarmonic() {
        let phrase = "رب زدني علما يا رب"
        XCTAssertGreaterThanOrEqual(ArabicNormalize.compact(phrase).count, 12)
        let text = Array(repeating: phrase, count: 4).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, phrase)
        XCTAssertEqual(pattern?.occurrences.count, 4)
    }

    func testGenuineCompoundPhraseSurvivesAntiHarmonicSuppression() {
        let first = "رب زدني علما يا رب"
        let second = "سبحان ربي العظيم وبحمده"
        let compound = "\(first) \(second)"
        let text = Array(repeating: compound, count: 2).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, compound)
        XCTAssertEqual(pattern?.occurrences.count, 2)
    }

    func testMinerRejectsPeriodicRunOnAndSelectsFundamentalPeriod() {
        // Exact Session 23:10 seg0 transcript (3 full reps + 4th-rep prefix with leading ف)
        let seg0 = "استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم فاستغفر الله العظيم ان الله"
        let buffer = makeBuffer(segments: [(seg0, 15.06)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, "استغفر الله العظيم ان الله غفور رحيم")
        XCTAssertEqual(pattern?.occurrences.count, 3)
        XCTAssertEqual(pattern?.occurrenceTexts.count, 3)
    }

    func testCleanThreePointEightRepsSelectsFullPhraseNotTruncatedPrefix() {
        let full = "استغفر الله العظيم ان الله غفور رحيم"
        let partial = "استغفر الله العظيم ان الله غفور"
        let text = ([full, full, full, partial]).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, full)
        XCTAssertEqual(pattern?.occurrences.count, 3)
    }


    func testMinerSelectsFullPhraseWhenTrailingPartialMissesOnlyTwoCharacters() {
        let full = "رب زدني علما نافعا وارزقني فهما ويقينا يا"
        let partial = "رب زدني علما نافعا وارزقني فهما ويقينا"
        XCTAssertEqual(ArabicNormalize.compact(full).count, 34)
        XCTAssertEqual(ArabicNormalize.compact(partial).count, 32)
        let text = [full, full, full, partial].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, ArabicNormalize.normalize(full))
        XCTAssertEqual(pattern?.occurrences.count, 3)
    }


    func testMinerSelectsFullPhraseWhenTrailingPartialMissesOnlyOneCharacter() {
        let full = "رب زدني علما نافعا وارزقني فهما ويقينا يا"
        let partial = "رب زدني علما نافعا وارزقني فهما ويقينا ي"
        XCTAssertEqual(ArabicNormalize.compact(full).count, 34)
        XCTAssertEqual(ArabicNormalize.compact(partial).count, 33)
        let text = [full, full, full, partial].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, ArabicNormalize.normalize(full))
        XCTAssertEqual(pattern?.occurrences.count, 3)
    }

    func testMinerRejectsBlurredTemplateWhoseMedoidMatchesKnownForm() {
        // Exact Session 23:02 36.78s transcript where blurred template (len 24)
        // smuggled known-duplicate medoid "واستغفر الله العظيم ان الله" past isKnownTemplate
        let seg = "رحيم واستغفر الله على عظيم ان الله غفو واستغفر الله العظيم ان الله غفور رحيم"
        let buffer = makeBuffer(segments: [(seg, 36.78)])
        let known = [ArabicNormalize.compact("استغفر الله العظيم الا الله غفور")]

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: known)

        XCTAssertNil(pattern, "medoid must pass isKnownTemplate so a blurred raw template cannot smuggle a duplicate")
    }

    func testSelfEchoingPhraseSurvivesPeriodicRunOnFilter() {
        let phrase = "رب زدني علما يا رب"
        let text = Array(repeating: phrase, count: 4).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, phrase)
        XCTAssertEqual(pattern?.occurrences.count, 4)
    }

    func testBukhariCompoundSurvivesPeriodicRunOnFilter() {
        let bukhari = "سبحان الله وبحمده سبحان الله العظيم"
        let text = Array(repeating: bukhari, count: 3).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])

        XCTAssertEqual(pattern?.arabic, bukhari)
        XCTAssertEqual(pattern?.occurrences.count, 3)
    }

    func testFatihaOpeningWithRahmanRaheemTwiceDoesNotDiscover() {
        let fatihaOpening = "بسم الله الرحمن الرحيم الحمد لله رب العالمين الرحمن الرحيم"
        let buffer = makeBuffer(segments: [(fatihaOpening, 0)])

        XCTAssertNil(RepetitionMiner.mine(buffer: buffer, knownCompactForms: []))
    }

    func testStutterLoopDoesNotDiscoverBecauseOfEntropyGuard() {
        let text = Array(repeating: "اااااا", count: 6).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        XCTAssertNil(RepetitionMiner.mine(buffer: buffer, knownCompactForms: []))
    }

    func testDistantRefrainBeyondSixSecondsDoesNotDiscover() {
        let verse = "لا إله إلا أنت سبحانك إني كنت من الظالمين"
        let buffer = makeBuffer(segments: [
            (verse, 0),
            (verse, 10.1),
        ])

        XCTAssertNil(RepetitionMiner.mine(buffer: buffer, knownCompactForms: []))
    }

    func testCasualArabicProseDoesNotDiscover() {
        let prose = "أعلنت وزارة التعليم اليوم عن جدول الاختبارات النهائية وقال المتحدث إن النتائج ستصدر الأسبوع المقبل"
        let buffer = makeBuffer(segments: [(prose, 0)])

        XCTAssertNil(RepetitionMiner.mine(buffer: buffer, knownCompactForms: []))
    }

    func testSuperPhraseContainingLibraryPrefixDiscoversAsIntactPhrase() {
        let superPhrase = "سبحان الله عدد ما خلق في السماء"
        let text = [superPhrase, superPhrase].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])
        let known = [ArabicNormalize.compact("سبحان الله")]

        let pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: known)

        XCTAssertEqual(pattern?.arabic, ArabicNormalize.normalize(superPhrase))
        XCTAssertEqual(pattern?.occurrences.count, 2)
    }

    func testExactLibraryPhraseIsNotRediscovered() {
        let phrase = "سبحان الله"
        let text = Array(repeating: phrase, count: 3).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])
        let known = [ArabicNormalize.compact(phrase)]

        XCTAssertNil(RepetitionMiner.mine(buffer: buffer, knownCompactForms: known))
    }

    func testMinerPerformanceOnFullRollingBuffer() {
        let phrase = "رب زدني علما"
        var text = ""
        while ArabicNormalize.compact(text).count < 640 {
            text += phrase + " "
        }
        let buffer = makeBuffer(segments: [(text, 0)])
        XCTAssertEqual(buffer.compactCount, 600)

        let start = Date()
        var pattern: DiscoveredPattern?
        for _ in 0..<3 {
            pattern = RepetitionMiner.mine(buffer: buffer, knownCompactForms: [])
        }
        let elapsed = Date().timeIntervalSince(start) / 3
        print("MINER_BENCH: \(elapsed * 1000)ms per 600-char buffer")
        XCTAssertNotNil(pattern)
        #if DEBUG
        XCTAssertLessThan(elapsed, 1.0, "miner regression (debug budget)")
        #else
        XCTAssertLessThan(elapsed, 0.010, "miner must remain single-digit-ms per 600-char buffer in release")
        #endif
    }

    // MARK: - FreeformDetectionPipeline

    func testPipelineDiscoversUnknownPhraseAndOpensCommittedBlockAtomically() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let text = Array(repeating: "رب زدني علما", count: 3).joined(separator: " ")

        let result = pipeline.ingestFinal(text: text, at: 0)

        XCTAssertNotNil(result.newlyDiscovered)
        XCTAssertTrue(result.decodedPath.isEmpty)
        XCTAssertTrue(result.hadActivity)
        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 3)
        XCTAssertEqual(pipeline.engine.blocks.first?.dhikrId, result.newlyDiscovered?.id)
        XCTAssertEqual(pipeline.engine.activeBlock?.dhikrId, result.newlyDiscovered?.id)
    }

    func testPipelineCountsSubsequentRepsThroughPromotedEphemeralNeedleWithoutRediscovery() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let phrase = "رب زدني علما"
        let first = pipeline.ingestFinal(text: Array(repeating: phrase, count: 3).joined(separator: " "), at: 0)
        guard let discoveredId = first.newlyDiscovered?.id else {
            XCTFail("expected initial discovery")
            return
        }

        let second = pipeline.ingestFinal(text: Array(repeating: phrase, count: 2).joined(separator: " "), at: 2)

        XCTAssertNil(second.newlyDiscovered)
        XCTAssertEqual(second.decodedPath.filter { $0.dhikrId == discoveredId }.count, 2)
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 5)
        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
    }

    func testVolatilePartialCountsActiveDiscoveredNeedleWithoutMutatingCommittedState() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let phrase = "رب زدني علما"
        _ = pipeline.ingestFinal(text: Array(repeating: phrase, count: 3).joined(separator: " "), at: 0)
        let committed = pipeline.engine.blocks.first?.count

        let volatileCount = pipeline.volatileActiveReps(inPartial: Array(repeating: phrase, count: 2).joined(separator: " "))

        XCTAssertEqual(volatileCount, 2)
        XCTAssertEqual(pipeline.engine.blocks.first?.count, committed)
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
    }

    func testOpenSetDisabledKeepsClosedSetBaselineAndNeverDiscovers() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [], openSetEnabled: false)
        let text = Array(repeating: "رب زدني علما", count: 3).joined(separator: " ")

        let result = pipeline.ingestFinal(text: text, at: 0)

        XCTAssertNil(result.newlyDiscovered)
        XCTAssertFalse(result.hadActivity)
        XCTAssertTrue(pipeline.engine.blocks.isEmpty)
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
    }

    func testHighCoverageLibraryStraddleFeedsTrailingUnknownResidualAcrossSegments() {
        let subhanallah = Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33)
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [subhanallah])
        let unknown = "رب زدني علما"
        let libraryPart = Array(repeating: "سبحان الله", count: 4).joined(separator: " ")

        let first = pipeline.ingestFinal(text: "\(libraryPart) \(unknown)", at: 0)
        XCTAssertNil(first.newlyDiscovered)
        XCTAssertEqual(pipeline.engine.blocks.first?.dhikrId, "subhanallah")
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 4)

        _ = pipeline.ingestFinal(text: unknown, at: 1)
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
        let third = pipeline.ingestFinal(text: unknown, at: 2)

        XCTAssertNotNil(third.newlyDiscovered)
        XCTAssertEqual(third.newlyDiscovered?.occurrences.count, 3)
        XCTAssertEqual(pipeline.engine.blocks.count, 2)
        XCTAssertEqual(pipeline.engine.blocks.first?.dhikrId, "subhanallah")
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 4)
        XCTAssertEqual(pipeline.engine.activeBlock?.dhikrId, third.newlyDiscovered?.id)
    }

    func testFullyCoveredLibrarySegmentResetsLingeringResidualNoise() {
        let subhanallah = Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33)
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [subhanallah])
        let unknown = "رب زدني علما"

        _ = pipeline.ingestFinal(text: Array(repeating: unknown, count: 2).joined(separator: " "), at: 0)
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
        _ = pipeline.ingestFinal(text: Array(repeating: "سبحان الله", count: 2).joined(separator: " "), at: 1)
        XCTAssertEqual(pipeline.engine.activeBlock?.dhikrId, "subhanallah")

        let result = pipeline.ingestFinal(text: unknown, at: 2)

        XCTAssertNil(result.newlyDiscovered, "the high-coverage library segment must reset the earlier two residual reps")
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
    }

    func testPromoteDiscoveredMigratesBlocksNeedlesAndMilestoneMemory() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let phrase = "رب زدني علما"
        var milestones: [(String, Int)] = []
        pipeline.engine.onMilestone = { milestones.append(($0, $1)) }
        let initialText = Array(repeating: phrase, count: 34).joined(separator: " ")
        let discovery = pipeline.ingestFinal(text: initialText, at: 0)
        guard let discoveredId = discovery.newlyDiscovered?.id else {
            XCTFail("expected discovery")
            return
        }
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 34)
        XCTAssertEqual(milestones.count, 1)
        XCTAssertEqual(milestones.first?.0, discoveredId)
        XCTAssertEqual(milestones.first?.1, 33)

        let saved = Dhikr(
            id: "rabbi-zidni-ilma",
            arabic: "رب زدني علما",
            transliteration: "Rabbi zidni ilman",
            defaultTarget: 100
        )
        pipeline.promoteDiscovered(from: discoveredId, to: saved)

        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
        XCTAssertFalse(pipeline.isDiscovered(discoveredId))
        XCTAssertEqual(pipeline.engine.blocks.map(\.dhikrId), [saved.id])
        XCTAssertEqual(pipeline.engine.totalsByDhikr[saved.id], 34)
        XCTAssertEqual(pipeline.displayArabic(for: saved.id), saved.arabic)
        XCTAssertEqual(pipeline.displayLabel(for: saved.id), saved.transliteration)

        _ = pipeline.ingestFinal(text: phrase, at: 2)
        XCTAssertEqual(pipeline.engine.totalsByDhikr[saved.id], 35)
        XCTAssertEqual(milestones.filter { $0.1 == 33 }.count, 1, "promotion must not refire the already-crossed 33")
    }

    func testPipelineDoesNotRediscoverExactLibraryPhrase() {
        let subhanallah = Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33)
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [subhanallah])

        let result = pipeline.ingestFinal(text: Array(repeating: "سبحان الله", count: 3).joined(separator: " "), at: 0)

        XCTAssertNil(result.newlyDiscovered)
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
        XCTAssertEqual(pipeline.engine.blocks.first?.dhikrId, "subhanallah")
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 3)
    }

    func testPipelineDoesNotRediscoverBoundaryRotationOfActiveDiscoveredNeedle() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let firstSegment = "لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت"
        let secondSegment = "سبحانك اني كنت من الظالمين لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت سبحانك اني كنت"

        let first = pipeline.ingestFinal(text: firstSegment, at: 14.06)
        guard let originalId = first.newlyDiscovered?.id else {
            XCTFail("expected the initial long verse discovery")
            return
        }

        let second = pipeline.ingestFinal(text: secondSegment, at: 26.18, continuesPreviousSegment: true)

        XCTAssertNil(second.newlyDiscovered, "the split continuation must not spawn a rotated duplicate")
        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertEqual(pipeline.engine.totalsByDhikr[originalId], 4)
    }

    func testMumbledIstighfarDoesNotPromoteRepeatedStemHarmonic() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar)
        _ = pipeline.ingestFinal(text: "استغفر الله استغفر الله استغفر الله استغفر", at: 4.91)
        _ = pipeline.ingestFinal(text: "استغفر الله استغفر مستغفرك استغفر", at: 11.06)
        let result = pipeline.ingestFinal(text: "استغفر استغفر استغفر", at: 15.09)

        XCTAssertNil(result.newlyDiscovered)
    }

    func testSubminimumRepeatedWordHarmonicDoesNotDiscover() {
        let text = Array(repeating: "استغفر", count: 6).joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])

        XCTAssertNil(RepetitionMiner.mine(buffer: buffer, knownCompactForms: []))
    }

    func testPipelineDoesNotStitchIndependentSegmentsAcrossPauses() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let verse = "لا اله الا انت سبحانك اني كنت من الظالمين"
        _ = pipeline.ingestFinal(text: [verse, verse].joined(separator: " "), at: 0)
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 2)

        _ = pipeline.ingestFinal(text: "لا اله الا انت", at: 20)
        _ = pipeline.ingestFinal(text: "سبحانك اني كنت من الظالمين", at: 40)

        XCTAssertEqual(pipeline.engine.blocks.first?.count, 2)
    }

    func testPipelineStitchesOnlyExplicitForcedCapContinuations() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let verse = "لا اله الا انت سبحانك اني كنت من الظالمين"
        _ = pipeline.ingestFinal(text: [verse, verse].joined(separator: " "), at: 0)

        _ = pipeline.ingestFinal(text: "لا اله الا انت", at: 12)
        _ = pipeline.ingestFinal(text: "سبحانك اني كنت من الظالمين", at: 14, continuesPreviousSegment: true)

        XCTAssertEqual(pipeline.engine.blocks.first?.count, 3)
    }

    func testPipelineDiscoversSuperPhraseContainingLibraryPrefix() {
        let subhanallah = Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33)
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [subhanallah])
        let superPhrase = "سبحان الله عدد ما خلق في السماء"

        let result = pipeline.ingestFinal(text: [superPhrase, superPhrase].joined(separator: " "), at: 0)

        XCTAssertNotNil(result.newlyDiscovered)
        XCTAssertEqual(result.newlyDiscovered?.arabic, ArabicNormalize.normalize(superPhrase))
        XCTAssertEqual(pipeline.engine.activeBlock?.dhikrId, result.newlyDiscovered?.id)
        XCTAssertEqual(pipeline.engine.blocks.count, 1, "low coverage must feed the intact superphrase, not a library block")
    }


    func testLibraryToUnknownStraddleDoesNotMintShiftedCrossBoundaryDiscovery() {
        let subhanallah = Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33)
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [subhanallah])
        let first = pipeline.ingestFinal(
            text: "سبحان الله سبحان الله سبحان الله سبحان الله سبحان الله سبحان الله رب زدني علما",
            at: 14.05
        )

        XCTAssertNil(first.newlyDiscovered)
        XCTAssertEqual(pipeline.engine.totalsByDhikr["subhanallah"], 6)
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)

        let second = pipeline.ingestFinal(
            text: Array(repeating: "رب زدني علما", count: 7).joined(separator: " "),
            at: 25.06
        )

        XCTAssertEqual(second.newlyDiscovered?.arabic, "رب زدني علما")
        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertEqual(pipeline.engine.totalsByDhikr["subhanallah"], 6)
    }

    func testPipelineCountsLongDiscoveryAcrossForcedCapTranscriptBoundaries() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let segments = [
            "لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت",
            "سبحانك اني كنت من الظالمين لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت سبحانك اني كنت",
            "من الظالمين لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت سبحانك اني كنت من الظالمين",
            "لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت سبحانك اني كنت من الظالمين لا اله الا انت",
            "سبحانك اني كنت من الظالمين",
        ]
        let times = [14.05, 26.18, 38.66, 50.56, 52.38]

        for (text, time) in zip(segments, times) {
            _ = pipeline.ingestFinal(text: text, at: time, continuesPreviousSegment: time > 14.05)
        }

        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 10)
    }

    func testPipelineRestoringDiscoveredBlockRehydratesEphemeralNeedleAndLabel() {
        let restored = FreeformBlock(
            id: 1,
            dhikrId: "discovered-restored",
            count: 4,
            discoveredArabic: "رب زدني علما"
        )
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [], restoring: [restored])

        XCTAssertTrue(pipeline.isDiscovered(restored.dhikrId))
        XCTAssertEqual(pipeline.displayArabic(for: restored.dhikrId), "رب زدني علما")
        XCTAssertEqual(pipeline.displayLabel(for: restored.dhikrId), "رب زدني علما")
        XCTAssertEqual(pipeline.engine.blocks.map(\.id), [restored.id])
        XCTAssertEqual(pipeline.engine.blocks.map(\.dhikrId), [restored.dhikrId])
        XCTAssertEqual(pipeline.engine.blocks.map(\.count), [restored.count])

        let result = pipeline.ingestFinal(text: "رب زدني علما", at: 10)

        XCTAssertNil(result.newlyDiscovered)
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
        XCTAssertEqual(pipeline.engine.blocks.first?.count, 5)
        XCTAssertEqual(pipeline.engine.activeBlock?.dhikrId, restored.dhikrId)
    }
    // MARK: - Discovery quality pipeline integration


    func testSession2310FirstSegmentMinerSelectsFundamentalDespiteLibraryPrefix() {
        let seg = "استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم فاستغفر الله العظيم ان الله"
        let buffer = makeBuffer(segments: [(seg, 0)])

        let pattern = RepetitionMiner.mine(
            buffer: buffer,
            knownCompactForms: DhikrLibrary.builtinAdhkar.flatMap(\.compactForms)
        )

        XCTAssertEqual(pattern?.arabic, "استغفر الله العظيم ان الله غفور رحيم")
        XCTAssertEqual(pattern?.occurrences.count, 3)
    }

    func testSession2302TranscriptsSelfCorrectWithoutDuplicateFragmentation() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar)
        let segments: [(String, TimeInterval, Bool)] = [
            ("واستغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم الا الله غفور استغفر الله العظيم الا الله", 14.61, false),
            ("غفور واستغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم واستغفر الله العظيم", 26.90, true),
            ("رحيم واستغفر الله على عظيم ان الله غفو واستغفر الله العظيم ان الله غفور رحيم", 36.78, true),
            ("استغفر الله العظيم ان الله ما ففور رحيم استغفر الله العديه إن الله غفور رحيم أستغفر الله لعبد", 51.34, false),
            ("غفور رحيم استغفر الله على الله غفور رحيم ونستغفر الله العظيم الاب", 64.04, true),
        ]
        var discoveryCount = 0
        for (text, t, cont) in segments {
            let res = pipeline.ingestFinal(text: text, at: t, continuesPreviousSegment: cont)
            if res.newlyDiscovered != nil { discoveryCount += 1 }
        }

        XCTAssertEqual(discoveryCount, 1, "must not spawn a second duplicate discovered id")
        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertNil(pipeline.engine.totalsByDhikr["istighfar-alazim-plain"], "must not open a premature library prefix block on seg0")
        let onlyId = pipeline.discoveredAdhkar.keys.first!
        XCTAssertEqual(pipeline.displayArabic(for: onlyId), "استغفر الله العظيم ان الله غفور رحيم")
        XCTAssertGreaterThanOrEqual(pipeline.engine.totalsByDhikr[onlyId] ?? 0, 9)
    }

    func testSession2310TranscriptsDiscoverFundamentalPhraseAndCountAccurately() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar)
        let segments: [(String, TimeInterval, Bool)] = [
            ("استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم فاستغفر الله العظيم ان الله", 15.06, false),
            ("الرحيم استغفر الله العظيم ان الله غفور رحيم استغفر وكالعظيم ان الله غفور", 21.48, true),
            ("واستغفر الله العظيم الا الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 28.84, false),
            ("استغفر الله العظيم ان الله رسول استغفر الله العظيم ان الله غفر رحيم", 36.67, false),
            ("استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 54.86, false),
            ("استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 66.97, true),
            ("استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم", 79.59, true),
        ]
        for (text, t, cont) in segments {
            _ = pipeline.ingestFinal(text: text, at: t, continuesPreviousSegment: cont)
        }

        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertNil(pipeline.engine.totalsByDhikr["istighfar-alazim-plain"])
        let onlyId = pipeline.discoveredAdhkar.keys.first!
        XCTAssertEqual(pipeline.displayArabic(for: onlyId), "استغفر الله العظيم ان الله غفور رحيم")
        XCTAssertGreaterThanOrEqual(pipeline.engine.totalsByDhikr[onlyId] ?? 0, 16)
    }

    func testSession2257NegativeControlProducesZeroDiscoveries() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar)
        let segments: [(String, TimeInterval)] = [
            ("فاستغفر الله العظيم رب رحيم استغناء", 9.75),
            ("استغفر الله على اي منف الله", 19.73),
            ("نستغفر الله العظيم الا الله العظيم", 33.85),
            ("استغفر الله س الا الله مقصود", 41.90),
            ("استاذ ستانف المستوى في ستونس", 57.66),
            ("استغفر الله العظيم إن الله الرحيم استغفر الله العظيم إلا الله", 70.09),
            ("سوف", 82.36), ("المصنع", 91.77), ("كده", 96.23),
        ]
        for (text, t) in segments {
            let res = pipeline.ingestFinal(text: text, at: t)
            XCTAssertNil(res.newlyDiscovered)
        }
        XCTAssertTrue(pipeline.discoveredAdhkar.isEmpty)
    }

    func testManualEditLocksDiscoveryAgainstSubsequentConsensusUpdates() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let first = pipeline.ingestFinal(text: "رب زدني علما رب زدني علما رب زدني علما", at: 0)
        let id = first.newlyDiscovered!.id

        XCTAssertTrue(pipeline.updateDiscoveredArabic(id: id, arabic: "رب زدني علما نافعا"))
        XCTAssertEqual(pipeline.displayArabic(for: id), "رب زدني علما نافعا")
        XCTAssertEqual(pipeline.engine.totalsByDhikr[id], 3)

        _ = pipeline.ingestFinal(text: "رب زدني علما نافعا رب زدني علما نافعا", at: 5)
        XCTAssertEqual(pipeline.engine.totalsByDhikr[id], 5)
        XCTAssertEqual(pipeline.displayArabic(for: id), "رب زدني علما نافعا")
    }

    func testManualMergeUnifiesBlocksTotalsAndMilestones() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let d1 = pipeline.ingestFinal(text: Array(repeating: "رب زدني علما", count: 3).joined(separator: " "), at: 0).newlyDiscovered!
        let d2 = pipeline.ingestFinal(text: Array(repeating: "اللهم بارك لنا في اوقاتنا يا رب", count: 2).joined(separator: " "), at: 20).newlyDiscovered!

        XCTAssertTrue(pipeline.mergeDiscovered(from: d2.id, into: d1.id))
        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertNil(pipeline.discoveredAdhkar[d2.id])
        XCTAssertEqual(pipeline.engine.totalsByDhikr[d1.id], 5)
        XCTAssertNil(pipeline.engine.totalsByDhikr[d2.id])
    }

    func testHighCoverageShortSuperPhraseMinesBeforeLibraryPrefixColdStart() {
        let subhanallah = Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "", defaultTarget: 33)
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [subhanallah])
        let superPhrase = "سبحان الله عدد"

        let result = pipeline.ingestFinal(text: Array(repeating: superPhrase, count: 3).joined(separator: " "), at: 0)

        XCTAssertNotNil(result.newlyDiscovered)
        XCTAssertEqual(pipeline.engine.blocks.count, 1)
        XCTAssertNil(pipeline.engine.totalsByDhikr["subhanallah"], "short high-coverage superphrase must not open a premature prefix block")
    }

    func testAutoMergeDoesNotDoubleCountOccurrencesAlreadyCommittedAsShorterNeedle() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let short = "رب زدني علما"
        let long = "رب زدني علما خير"
        let first = pipeline.ingestFinal(text: Array(repeating: short, count: 3).joined(separator: " "), at: 0)
        let id = first.newlyDiscovered!.id

        _ = pipeline.ingestFinal(text: "كلام \(long) سمعتها \(long)", at: 5)
        let result = pipeline.ingestFinal(text: "قرانا \(long) كلام", at: 10)

        XCTAssertEqual(result.mergedInto, id)
        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertEqual(pipeline.engine.totalsByDhikr[id], 6, "three original reps plus three longer reps; already-committed containment matches must not be counted twice")
    }

    func testReminingOriginalBirthSurfaceDoesNotOverwriteManualLock() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: [])
        let original = "رب زدني علما"
        let first = pipeline.ingestFinal(text: Array(repeating: original, count: 3).joined(separator: " "), at: 0)
        let id = first.newlyDiscovered!.id
        let corrected = "لا اله الا الله محمد رسول الله"
        XCTAssertTrue(pipeline.updateDiscoveredArabic(id: id, arabic: corrected))

        let second = pipeline.ingestFinal(text: Array(repeating: original, count: 3).joined(separator: " "), at: 5)

        XCTAssertNil(second.newlyDiscovered)
        XCTAssertEqual(pipeline.discoveredAdhkar.count, 1)
        XCTAssertEqual(pipeline.displayArabic(for: id), corrected)
        XCTAssertEqual(pipeline.discoverySnapshot(for: id)?.locked, true)
    }

    func testRestoredDiscoveryPreservesManualLockState() {
        let original = FreeformDetectionPipeline(libraryAdhkar: [])
        let first = original.ingestFinal(text: Array(repeating: "رب زدني علما", count: 3).joined(separator: " "), at: 0)
        let id = first.newlyDiscovered!.id
        XCTAssertTrue(original.updateDiscoveredArabic(id: id, arabic: "رب زدني علما نافعا"))
        let snapshot = original.discoverySnapshot(for: id)
        let block = FreeformBlock(
            id: 1,
            dhikrId: id,
            count: 3,
            discoveredArabic: original.displayArabic(for: id),
            discoveryLocked: snapshot?.locked,
            discoveryConverged: snapshot?.converged,
            discoverySamples: snapshot?.samples,
            discoveryBirthCompacts: original.discoveryBirthCompacts(for: id)
        )

        let restored = FreeformDetectionPipeline(libraryAdhkar: [], restoring: [block])

        XCTAssertEqual(restored.discoverySnapshot(for: id)?.locked, true)
        XCTAssertEqual(restored.displayArabic(for: id), "رب زدني علما نافعا")
    }

    func testMinerSuppressesCyclicSubstringOfLongLibraryFormAtFiftyEightPercent() {
        let fragment = "الحمد وهو علي كل شي قدير لا اله الا الله"
        let text = [fragment, fragment].joined(separator: " ")
        let buffer = makeBuffer(segments: [(text, 0)])
        let known = [ArabicNormalize.compact("لا إله إلا الله وحده لا شريك له له الملك وله الحمد وهو على كل شيء قدير")]

        XCTAssertNil(
            RepetitionMiner.mine(buffer: buffer, knownCompactForms: known),
            "a 31/53 (58.5%) exact cyclic substring of tahlil-wahdahu must not spawn an independent discovery"
        )
    }

    func testDiscoveryDoesNotBlockStitchedFourthRepAfterFilteredTrailingPrefix() {
        let pipeline = FreeformDetectionPipeline(libraryAdhkar: DhikrLibrary.builtinAdhkar)
        let seg0 = "استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم استغفر الله العظيم ان الله غفور رحيم فاستغفر الله العظيم ان الله"
        let seg1 = "غفور رحيم استغفر الله العظيم ان الله غفور رحيم"

        let r0 = pipeline.ingestFinal(text: seg0, at: 15.0, continuesPreviousSegment: false)
        guard let id = r0.newlyDiscovered?.id else {
            XCTFail("expected discovery on seg0")
            return
        }
        XCTAssertEqual(pipeline.engine.totalsByDhikr[id], 3)

        _ = pipeline.ingestFinal(text: seg1, at: 21.4, continuesPreviousSegment: true)
        XCTAssertEqual(pipeline.engine.totalsByDhikr[id], 5,
                       "the stitched 4th rep plus the 5th rep in seg1 must both count (filtered prefix must not poison ingestedIntervals)")
    }

}
