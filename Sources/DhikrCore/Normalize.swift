import Foundation

/// Arabic text normalization for dhikr matching.
/// Table validated in production by both major competitors (see docs/research/).
public enum ArabicNormalize {

    /// Full normalization: NFC, strip diacritics/tatweel, unify letter variants,
    /// strip non-alphanumerics, collapse whitespace, lowercase.
    public static func normalize(_ s: String) -> String {
        var out = s.precomposedStringWithCanonicalMapping
        // Strip Arabic diacritics (harakat), Quranic signs, and tatweel.
        out = out.replacingOccurrences(
            of: "[\u{0610}-\u{061A}\u{064B}-\u{065F}\u{0670}\u{06D6}-\u{06ED}\u{0640}]",
            with: "", options: .regularExpression)

        var result = ""
        result.reserveCapacity(out.count)
        for ch in out {
            switch ch {
            case "أ", "إ", "آ", "ٱ", "ٲ": result.append("ا")
            case "ى", "ی", "ئ": result.append("ي")
            case "ة", "ۃ", "ھ", "ہ": result.append("ه")
            case "ؤ": result.append("و")
            case "\u{0621}": break  // standalone hamza ء — dropped: Nawah emits it inconsistently
            case "ک": result.append("ك")
            default: result.append(ch)
            }
        }
        result = result.replacingOccurrences(of: "[^\\p{L}\\p{N}\\s]", with: " ", options: .regularExpression)
        result = result.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return result.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Compact form: normalized with all spaces removed.
    /// Enables matching back-to-back repetitions regardless of ASR spacing.
    public static func compact(_ s: String) -> String {
        normalize(s).replacingOccurrences(of: " ", with: "")
    }

    /// Provenance map for the compact form: for each UTF16 position in
    /// `compact(s)`, the UTF16 offset in `s.precomposedStringWithCanonicalMapping`
    /// of the source character it came from.
    ///
    /// Whitespace and punctuation produce no compact output, so only letter/number
    /// characters appear in the map. The map replicates `normalize` exactly —
    /// diacritic stripping, letter unification, hamza drop, lowercasing — so
    /// `map.count == compact(s).utf16.count` always holds.
    public static func compactIndexMap(_ s: String) -> [Int] {
        let nfc = s.precomposedStringWithCanonicalMapping
        let units = Array(nfc.utf16)
        var map: [Int] = []
        map.reserveCapacity(units.count)
        for (index, unit) in units.enumerated() {
            // Diacritics (harakat), Quranic signs, tatweel — stripped, no output.
            if (0x0610...0x061A).contains(unit) || (0x064B...0x065F).contains(unit)
                || unit == 0x0670 || (0x06D6...0x06ED).contains(unit) || unit == 0x0640 {
                continue
            }
            guard let scalar = Unicode.Scalar(unit) else { continue }
            if scalar == "\u{0621}" { continue }  // standalone hamza — dropped
            let mapped: Unicode.Scalar
            switch scalar {
            case "أ", "إ", "آ", "ٱ", "ٲ": mapped = "ا"
            case "ى", "ی", "ئ": mapped = "ي"
            case "ة", "ۃ", "ھ", "ہ": mapped = "ه"
            case "ؤ": mapped = "و"
            case "ک": mapped = "ك"
            default: mapped = scalar
            }
            let category = mapped.properties.generalCategory
            let isLetterOrNumber: Bool
            switch category {
            case .uppercaseLetter, .lowercaseLetter, .otherLetter, .titlecaseLetter, .modifierLetter,
                 .decimalNumber, .letterNumber, .otherNumber:
                isLetterOrNumber = true
            default:
                isLetterOrNumber = false
            }
            // Whitespace, punctuation, symbols: normalize turns them into spaces,
            // and compact removes all spaces — they contribute nothing.
            guard isLetterOrNumber else { continue }
            for _ in String(mapped).lowercased().utf16 {
                map.append(index)
            }
        }
        return map
    }
}
