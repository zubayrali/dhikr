import Foundation

public enum DhikrOrigin: String, Sendable, Equatable, Codable {
    case builtin
    case custom
    case discovered
}

/// A dhikr phrase the engine can count. `arabic` is the canonical form used for matching;
/// `variants` are alternative accepted forms (people recite salawat in many forms).
public struct Dhikr: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let arabic: String
    public let transliteration: String
    public let defaultTarget: Int
    public let variants: [String]
    public let origin: DhikrOrigin?
    /// True for forms that are meaningful only as repeated wirds. They never use
    /// the free-form long-form k=1 opening exception, even when very distinctive.
    public let requiresRepetition: Bool

    public init(id: String, arabic: String, transliteration: String, defaultTarget: Int, variants: [String] = [], origin: DhikrOrigin? = nil, requiresRepetition: Bool = false) {
        self.id = id
        self.arabic = arabic
        self.transliteration = transliteration
        self.defaultTarget = defaultTarget
        self.variants = variants
        self.origin = origin
        self.requiresRepetition = requiresRepetition
    }

    private enum CodingKeys: String, CodingKey {
        case id, arabic, transliteration, defaultTarget, variants, origin, requiresRepetition
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        arabic = try container.decode(String.self, forKey: .arabic)
        transliteration = try container.decode(String.self, forKey: .transliteration)
        defaultTarget = try container.decode(Int.self, forKey: .defaultTarget)
        variants = try container.decodeIfPresent([String].self, forKey: .variants) ?? []
        origin = try container.decodeIfPresent(DhikrOrigin.self, forKey: .origin)
        requiresRepetition = try container.decodeIfPresent(Bool.self, forKey: .requiresRepetition) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(arabic, forKey: .arabic)
        try container.encode(transliteration, forKey: .transliteration)
        try container.encode(defaultTarget, forKey: .defaultTarget)
        try container.encode(variants, forKey: .variants)
        try container.encodeIfPresent(origin, forKey: .origin)
        if requiresRepetition {
            try container.encode(true, forKey: .requiresRepetition)
        }
    }

    /// All compact match forms, longest first (longest-first ordering prevents a short
    /// form consuming the prefix of a longer one).
    public var compactForms: [String] {
        ([arabic] + variants)
            .map { ArabicNormalize.compact($0) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
    }
}

/// A step in a guided set: one dhikr and the target count for this session.
public struct SetStep: Sendable, Equatable, Codable {
    public let dhikrId: String
    public let target: Int
    public init(dhikrId: String, target: Int) {
        self.dhikrId = dhikrId
        self.target = target
    }
}

public struct DhikrSet: Sendable, Equatable, Identifiable, Codable {
    public let id: String
    public let name: String
    public let steps: [SetStep]
    public init(id: String, name: String, steps: [SetStep]) {
        self.id = id
        self.name = name
        self.steps = steps
    }
}

public enum DhikrLibrary {

    public static let builtinAdhkar: [Dhikr] = [
        Dhikr(id: "subhanallah", arabic: "سبحان الله", transliteration: "SubhanAllah", defaultTarget: 33),
        Dhikr(id: "alhamdulillah", arabic: "الحمد لله", transliteration: "Alhamdulillah", defaultTarget: 33),
        Dhikr(id: "allahuakbar", arabic: "الله أكبر", transliteration: "Allahu Akbar", defaultTarget: 34),
        Dhikr(id: "tahlil", arabic: "لا إله إلا الله", transliteration: "La ilaha illa Allah", defaultTarget: 100),
        Dhikr(id: "istighfar", arabic: "أستغفر الله", transliteration: "Astaghfirullah", defaultTarget: 100),
        Dhikr(id: "subhanallah-wabihamdih", arabic: "سبحان الله وبحمده", transliteration: "SubhanAllahi wa bihamdih", defaultTarget: 100),
        Dhikr(id: "subhanallah-alazim", arabic: "سبحان الله العظيم", transliteration: "SubhanAllahil 'Azim", defaultTarget: 100),
        Dhikr(id: "hawqala", arabic: "لا حول ولا قوة إلا بالله", transliteration: "La hawla wa la quwwata illa billah", defaultTarget: 100),
        Dhikr(id: "salawat", arabic: "اللهم صل على محمد", transliteration: "Allahumma salli 'ala Muhammad", defaultTarget: 100, variants: [
            "اللهم صل على سيدنا محمد",
            "اللهم صل على محمد وآله",
            "اللهم صل على محمد وعلى آل محمد",
            "اللهم صل على نبينا محمد",
            "اللهم صل وسلم على سيدنا محمد",
            "اللهم صل وسلم على محمد",
            "اللهم صل وسلم وبارك على سيدنا محمد",
            "اللهم صل وسلم وبارك على نبينا محمد",
            "اللهم صل وسلم وبارك على محمد",
            "صلى الله عليه وسلم",
        ]),

        // MARK: free-form library expansion (spec §6)
        // Sources: hisnul muslim morning/evening adhkar + common wirds.
        // LENGTH CEILING: one recitation rep must fit the 14s segment cap —
        // sayyid al-istighfar (~19s/rep, ~110 compact chars) is architecturally
        // undetectable and deliberately absent; it is a x1 wird anyway, so
        // repetition counting never mattered for it. Practical ceiling ~70 chars.
        // Quranic verses remain excluded by default — Quran recitation is an
        // explicit negative case. The only exceptions are canonical repeated
        // Qul wirds below, all repetition-gated so a one-off recitation opens
        // zero blocks. Still excluded: 21:87 (dhun-nun), Ayat al-Kursi, and
        // الحمد لله رب العالمين (Fatiha). Ultra-short forms (<7 compact chars)
        // are auto-excluded by the extractor.

        // repetition-gated Quranic wirds — canonical Qul surahs, with and
        // without Basmala accepted as forms of the same wird
        Dhikr(id: "surah-al-ikhlas", arabic: "قل هو الله أحد الله الصمد لم يلد ولم يولد ولم يكن له كفوا أحد",
              transliteration: "Surah Al-Ikhlas", defaultTarget: 3, variants: [
            "بسم الله الرحمن الرحيم قل هو الله أحد الله الصمد لم يلد ولم يولد ولم يكن له كفوا أحد",
        ], requiresRepetition: true),
        Dhikr(id: "surah-al-falaq", arabic: "قل أعوذ برب الفلق من شر ما خلق ومن شر غاسق إذا وقب ومن شر النفاثات في العقد ومن شر حاسد إذا حسد",
              transliteration: "Surah Al-Falaq", defaultTarget: 3, variants: [
            "بسم الله الرحمن الرحيم قل أعوذ برب الفلق من شر ما خلق ومن شر غاسق إذا وقب ومن شر النفاثات في العقد ومن شر حاسد إذا حسد",
        ], requiresRepetition: true),
        Dhikr(id: "surah-an-nas", arabic: "قل أعوذ برب الناس ملك الناس إله الناس من شر الوسواس الخناس الذي يوسوس في صدور الناس من الجنة والناس",
              transliteration: "Surah An-Nas", defaultTarget: 3, variants: [
            "بسم الله الرحمن الرحيم قل أعوذ برب الناس ملك الناس إله الناس من شر الوسواس الخناس الذي يوسوس في صدور الناس من الجنة والناس",
        ], requiresRepetition: true),

        // compounds — the rep unit is the compound, never its atomic pieces
        Dhikr(id: "bukhari-compound", arabic: "سبحان الله وبحمده سبحان الله العظيم",
              transliteration: "SubhanAllahi wa bihamdih, SubhanAllahil 'Azim", defaultTarget: 100),
        Dhikr(id: "baqiyat", arabic: "سبحان الله والحمد لله ولا إله إلا الله والله أكبر",
              transliteration: "Al-baqiyat al-salihat", defaultTarget: 100, variants: [
            "سبحان الله والحمد لله ولا إله إلا الله والله اكبر ولا حول ولا قوة إلا بالله",
        ]),
        Dhikr(id: "subhanallah-adad", arabic: "سبحان الله وبحمده عدد خلقه ورضا نفسه وزنة عرشه ومداد كلماته",
              transliteration: "SubhanAllahi wa bihamdih 'adada khalqih...", defaultTarget: 100, variants: [
            "سبحان الله عدد خلقه ورضا نفسه وزنة عرشه ومداد كلماته",
            "سبحان الله وبحمده عدد خلقه",
        ]),

        // istighfar family — DELIBERATE alternative forms are separate entries,
        // never variants: variants are for involuntary orthographic/phonetic
        // variation of one intended dhikr (salawat spellings), not for forms a
        // reciter deliberately chooses between. User evidence 2026-11-26:
        // reciting plain al-azim while the UI showed "wa atubu ilayh" read as
        // misattribution even though canonicalization worked as designed.
        // The prefix relationship is safe in BOTH directions: reciting the long
        // form, suffix verification rejects plain-alazim matches (continuation
        // و follows); reciting the plain form, the long form can't match (no tail).
        Dhikr(id: "istighfar-alazim-plain", arabic: "أستغفر الله العظيم",
              transliteration: "Astaghfirullah al-'Azim", defaultTarget: 100),
        Dhikr(id: "istighfar-alazim", arabic: "أستغفر الله العظيم وأتوب إليه",
              transliteration: "Astaghfirullahal-'azim wa atubu ilayh", defaultTarget: 100),
        Dhikr(id: "istighfar-long", arabic: "أستغفر الله الذي لا إله إلا هو الحي القيوم وأتوب إليه",
              transliteration: "Astaghfirullahalladhi la ilaha illa huwal-hayyul-qayyum", defaultTarget: 100),

        // tahlil family
        Dhikr(id: "tahlil-wahdahu", arabic: "لا إله إلا الله وحده لا شريك له له الملك وله الحمد وهو على كل شيء قدير",
              transliteration: "La ilaha illallahu wahdahu la sharika lah...", defaultTarget: 100),

        // hawqala family
        Dhikr(id: "hawqala-aliy", arabic: "لا حول ولا قوة إلا بالله العلي العظيم",
              transliteration: "La hawla wa la quwwata illa billahil-'aliyyil-'azim", defaultTarget: 100),

        // salawat ibrahimiya (long forms — k=1 candidates)
        Dhikr(id: "salawat-ibrahimiya", arabic: "اللهم صل على محمد وعلى آل محمد كما صليت على إبراهيم وعلى آل إبراهيم إنك حميد مجيد",
              transliteration: "Salawat ibrahimiya", defaultTarget: 100, variants: [
            "اللهم صل على محمد وعلى آل محمد كما صليت على إبراهيم إنك حميد مجيد",
            "اللهم صل وسلم وبارك على سيدنا محمد وعلى آله وصحبه أجمعين",
        ]),

        // morning/evening wirds (hisnul muslim, non-Quranic)
        Dhikr(id: "hasbunallah", arabic: "حسبنا الله ونعم الوكيل",
              transliteration: "Hasbunallahu wa ni'mal wakil", defaultTarget: 100),
        Dhikr(id: "hasbiyallahu-arshi", arabic: "حسبي الله لا إله إلا هو عليه توكلت وهو رب العرش العظيم",
              transliteration: "Hasbiyallahu la ilaha illa huwa...", defaultTarget: 7),
        Dhikr(id: "ya-hayyu", arabic: "يا حي يا قيوم برحمتك أستغيث",
              transliteration: "Ya hayyu ya qayyum birahmatika astaghith", defaultTarget: 40),
        Dhikr(id: "bismillah-illadhi", arabic: "بسم الله الذي لا يضر مع اسمه شيء في الأرض ولا في السماء وهو السميع العليم",
              transliteration: "Bismillahil-ladhi la yadurru...", defaultTarget: 3),
        Dhikr(id: "raditu", arabic: "رضيت بالله ربا وبالإسلام دينا وبمحمد نبيا",
              transliteration: "Raditu billahi rabba...", defaultTarget: 3, variants: [
            "رضيت بالله ربا وبالإسلام دينا وبمحمد صلى الله عليه وسلم نبيا",
        ]),
        Dhikr(id: "audu-bikalimatillah", arabic: "أعوذ بكلمات الله التامات من شر ما خلق",
              transliteration: "A'udhu bikalimatillahit-tammati min sharri ma khalaq", defaultTarget: 3),
        Dhikr(id: "allahumma-inni-asalukal-afwa", arabic: "اللهم إني أسألك العفو والعافية",
              transliteration: "Allahumma inni as'alukal-'afwa wal-'afiya", defaultTarget: 100, variants: [
            "اللهم إني أسألك العفو والعافية في الدنيا والآخرة",
        ]),
        Dhikr(id: "allahumma-afuwwun", arabic: "اللهم إنك عفو تحب العفو فاعف عني",
              transliteration: "Allahumma innaka 'afuwwun tuhibbul-'afwa fa'fu 'anni", defaultTarget: 100, variants: [
            "اللهم إنك عفو كريم تحب العفو فاعف عني",
        ]),
        Dhikr(id: "allahumma-aainni", arabic: "اللهم أعني على ذكرك وشكرك وحسن عبادتك",
              transliteration: "Allahumma a'inni 'ala dhikrika wa shukrika", defaultTarget: 40),
        Dhikr(id: "ya-muqallibal-qulub", arabic: "يا مقلب القلوب ثبت قلبي على دينك",
              transliteration: "Ya muqallibal-qulub thabbit qalbi 'ala dinik", defaultTarget: 40),
        Dhikr(id: "subhanal-malikil-quddus", arabic: "سبحان الملك القدوس",
              transliteration: "Subhanal-malikil-quddus", defaultTarget: 100),
        Dhikr(id: "rabbi-ghfirli", arabic: "رب اغفر لي ولوالدي",
              transliteration: "Rabbighfir li wa liwalidayy", defaultTarget: 100, variants: [
            "رب اغفر لي",
            "اللهم اغفر لي",
        ]),
        Dhikr(id: "allahumma-inni-audhu-bika-minal-hamm", arabic: "اللهم إني أعوذ بك من الهم والحزن والعجز والكسل والبخل والجبن وضلع الدين وغلبة الرجال",
              transliteration: "Allahumma inni a'udhu bika minal-hammi wal-hazan...", defaultTarget: 3),
        Dhikr(id: "allahumma-salli-wasallim-barik", arabic: "اللهم صل وسلم وبارك على نبينا محمد وعلى آله وصحبه أجمعين",
              transliteration: "Allahumma salli wa sallim wa barik...", defaultTarget: 100),
    ]

    public static let builtinSets: [DhikrSet] = [
        DhikrSet(id: "tasbih-after-prayer", name: "Tasbih after prayer", steps: [
            SetStep(dhikrId: "subhanallah", target: 33),
            SetStep(dhikrId: "alhamdulillah", target: 33),
            SetStep(dhikrId: "allahuakbar", target: 34),
        ]),
    ]

    /// Retired single-dhikr presets — never displayed (they are isomorphic to
    /// adhkar rows) but still resolvable so existing unfinished sessions resume.
    public static let legacySets: [DhikrSet] = [
        DhikrSet(id: "istighfar-100", name: "Istighfar ×100", steps: [SetStep(dhikrId: "istighfar", target: 100)]),
        DhikrSet(id: "salawat-100", name: "Salawat ×100", steps: [SetStep(dhikrId: "salawat", target: 100)]),
        DhikrSet(id: "subhanallah-wabihamdih-100", name: "SubhanAllahi wa bihamdih ×100", steps: [SetStep(dhikrId: "subhanallah-wabihamdih", target: 100)]),
        DhikrSet(id: "hawqala-100", name: "Hawqala ×100", steps: [SetStep(dhikrId: "hawqala", target: 100)]),
        DhikrSet(id: "tahlil-100", name: "Tahlil ×100", steps: [SetStep(dhikrId: "tahlil", target: 100)]),
        DhikrSet(id: "baqiyat-100", name: "Al-baqiyat al-salihat ×100", steps: [SetStep(dhikrId: "baqiyat", target: 100)]),
        DhikrSet(id: "bukhari-compound-100", name: "SubhanAllahi wa bihamdih, al-Azim ×100", steps: [SetStep(dhikrId: "bukhari-compound", target: 100)]),
        DhikrSet(id: "hasbunallah-100", name: "Hasbunallah ×100", steps: [SetStep(dhikrId: "hasbunallah", target: 100)]),
    ]

    /// The live library: builtins merged with the user's own additions.
    /// UserLibrary is re-read per access — cheap (small JSON) and always fresh.
    public static var userLibrary: UserLibrary {
        DhikrStore().loadUserLibrary()
    }

    public static var adhkar: [Dhikr] {
        builtinAdhkar + userLibrary.customAdhkar
    }

    /// Displayed compositions: tasbih-after-prayer (the one true builtin
    /// composition) plus everything the user composed. Single-dhikr builtin
    /// presets are deliberately absent — adhkar rows cover them.
    public static var sets: [DhikrSet] {
        builtinSets + userLibrary.customSets
    }

    public static func dhikr(_ id: String) -> Dhikr? {
        adhkar.first { $0.id == id }
    }

    public static func set(_ id: String) -> DhikrSet? {
        sets.first { $0.id == id } ?? legacySets.first { $0.id == id }
    }
}
