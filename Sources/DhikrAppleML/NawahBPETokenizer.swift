import Foundation

/// Minimal byte-pair encoder matching Nawah's `tokenizer_bpe1024.json` contract:
/// no normalizer, Metaspace pre-tokenizer (`▁`, prepend always, split on
/// whitespace), then rank-ordered BPE merges. Implemented locally so hypothesis
/// text can be scored without a Python tokenizer dependency.
public struct NawahBPETokenizer: Sendable {
    private struct PiecePair: Hashable {
        var left: String
        var right: String
    }

    private let vocab: [String: Int]
    private let mergeRanks: [PiecePair: Int]
    private let unknownID: Int

    public init(fileURL: URL) throws {
        let data = try Data(contentsOf: fileURL)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = root["model"] as? [String: Any],
              let vocab = model["vocab"] as? [String: Int],
              let merges = model["merges"] as? [[String]] else {
            throw NSError(domain: "NawahBPETokenizer", code: 1, userInfo: [NSLocalizedDescriptionKey: "invalid tokenizer JSON"])
        }
        self.vocab = vocab
        var ranks: [PiecePair: Int] = [:]
        ranks.reserveCapacity(merges.count)
        for (rank, pair) in merges.enumerated() where pair.count == 2 {
            ranks[PiecePair(left: pair[0], right: pair[1])] = rank
        }
        mergeRanks = ranks
        unknownID = vocab["<unk>"] ?? 1
    }

    public func encode(_ text: String) -> [Int] {
        var ids: [Int] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            ids.append(contentsOf: encodeWord(String(word)))
        }
        return ids
    }

    /// Conservative acoustic respacing for user-entered Arabic. BPE token count
    /// is a useful frequency proxy: a false concatenation such as `استغفرالله`
    /// tokenizes worse than the real words `استغفر الله`, while valid compounds
    /// such as `اللهم` do not improve when split. Split only on a strict token
    /// improvement (with a large unknown-token penalty), never on a tie.
    public func respaceForAcousticScoring(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).map { slice in
            respaceWord(String(slice))
        }.joined(separator: " ")
    }

    private func encodeWord(_ word: String) -> [Int] {
        var pieces = ["▁"]
        pieces.append(contentsOf: word.unicodeScalars.map(String.init))
        pieces = mergePieces(pieces)
        return pieces.map { vocab[$0] ?? unknownID }
    }

    private func tokenCost(_ ids: [Int]) -> Int {
        ids.count + 100 * ids.filter { $0 == unknownID }.count
    }

    private func respaceWord(_ word: String) -> String {
        let units = Array(word.utf16)
        let count = units.count
        guard count > 1 else { return word }
        func sliceString(_ lower: Int, _ upper: Int) -> String {
            String(decoding: units[lower..<upper], as: UTF16.self)
        }

        var costCache: [String: Int] = [:]
        func cost(_ lower: Int, _ upper: Int) -> Int {
            let part = sliceString(lower, upper)
            if let cached = costCache[part] { return cached }
            let value = tokenCost(encodeWord(part))
            costCache[part] = value
            return value
        }

        let unsplitCost = cost(0, count)
        var bestCost = [Int](repeating: 0, count: count + 1)
        var bestPieces = [Int](repeating: 1, count: count + 1)
        bestCost[count] = 0
        for start in stride(from: count - 1, through: 0, by: -1) {
            var best = Int.max
            var pieces = 1
            for end in (start + 1)...count {
                let tail = bestCost[end]
                guard tail < Int.max else { continue }
                let candidate = cost(start, end) + tail
                let candidatePieces = 1 + bestPieces[end]
                // Fewer pieces win ties inside the DP; the outer strict comparison
                // below still prevents respacing when the whole word is just as good.
                if candidate < best || (candidate == best && candidatePieces < pieces) {
                    best = candidate
                    pieces = candidatePieces
                }
            }
            bestCost[start] = best
            bestPieces[start] = pieces
        }
        guard bestCost[0] < unsplitCost else { return word }

        var output: [String] = []
        var index = 0
        while index < count {
            var chosenEnd = count
            var bestTail = Int.max
            var bestTailPieces = 0
            for end in (index + 1)...count {
                if cost(index, end) + bestCost[end] == bestCost[index] {
                    // Reconstruct the lexicographically compactest DP path.
                    if bestCost[end] < bestTail || (bestCost[end] == bestTail && bestPieces[end] < bestTailPieces) {
                        chosenEnd = end
                        bestTail = bestCost[end]
                        bestTailPieces = bestPieces[end]
                    }
                }
            }
            output.append(sliceString(index, chosenEnd))
            index = chosenEnd
        }
        return output.joined(separator: " ")
    }

    private func mergePieces(_ input: [String]) -> [String] {
        var pieces = input
        while pieces.count > 1 {
            var best: (pair: PiecePair, rank: Int)?
            for index in 0..<(pieces.count - 1) {
                let pair = PiecePair(left: pieces[index], right: pieces[index + 1])
                if let rank = mergeRanks[pair], rank < (best?.rank ?? Int.max) {
                    best = (pair, rank)
                }
            }
            guard let target = best?.pair else { break }
            var merged: [String] = []
            merged.reserveCapacity(pieces.count)
            var index = 0
            while index < pieces.count {
                if index + 1 < pieces.count,
                   pieces[index] == target.left,
                   pieces[index + 1] == target.right {
                    merged.append(target.left + target.right)
                    index += 2
                } else {
                    merged.append(pieces[index])
                    index += 1
                }
            }
            pieces = merged
        }
        return pieces
    }
}
