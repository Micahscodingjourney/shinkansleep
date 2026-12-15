//
//  StationCatalog.swift
//  Shinkansleep — Core
//
//  Every Shinkansen station on every line in `ShinkansenLine`, with English, kanji and
//  kana names, plus a forgiving, ranked autocomplete for the station picker.
//
//  Line membership has two layers:
//  - the line's own track (e.g. the Akita line is Morioka–Akita), and
//  - through-running stops where that line's named trains also board on another line's
//    track (Komachi boards at Tokyo, Ueno, Ōmiya and Sendai; Tsubasa at Tokyo, Ueno and
//    Ōmiya; Jōetsu and Hokuriku trains start at Tokyo). Those stations list the line too,
//    so a Tokyo commuter can pick "Akita" straight away. `StationCatalog.isOwnTrack`
//    tells the two apart.
//
//  Pure Foundation: compiles and is tested on Linux.
//

import Foundation

// MARK: - Station

/// A Shinkansen station.
struct ShinkansenStation: Sendable, Codable, Equatable, Hashable, Identifiable {
    /// Romaji slug, e.g. "shin-osaka".
    var id: String
    /// English name with macrons as commonly written, e.g. "Shin-Ōsaka".
    var nameEn: String
    /// Kanji name, e.g. "新大阪".
    var nameJa: String
    /// Hiragana reading, e.g. "しんおおさか".
    var kana: String
    /// Lines whose trains board here, own track first.
    var lines: [ShinkansenLine]
    /// Position along each line, counted from the line's Tokyo (or southern) end, 0-based.
    var order: [ShinkansenLine: Int]
    /// A big stop (most fast trains stop here); used to rank search results.
    var isMajor: Bool
}

extension ShinkansenStation {
    /// The line most people mean when they board here.
    var primaryLine: ShinkansenLine { lines[0] }

    /// e.g. "Sendai · 仙台".
    var displayName: String { "\(nameEn) · \(nameJa)" }

    /// True when the station is on `line`'s own track (not only a through-running stop).
    func isOnOwnTrack(of line: ShinkansenLine) -> Bool { StationCatalog.isOwnTrack(id, line) }
}

// MARK: - Catalog

enum StationCatalog {
    /// Every station, ordered by line (Tōkaidō first) and then along the line.
    static let all: [ShinkansenStation] = build()

    /// The station with this slug.
    static func station(id: String) -> ShinkansenStation? { byID[id] }

    /// Stations served by `line`, in order from its Tokyo/southern end (through-running
    /// stops included).
    static func stations(on line: ShinkansenLine) -> [ShinkansenStation] {
        (sequences[line] ?? []).compactMap { byID[$0] }
    }

    /// True when `stationID` is on `line`'s own track.
    static func isOwnTrack(_ stationID: String, _ line: ShinkansenLine) -> Bool {
        ownTrack[line]?.contains(stationID) ?? false
    }

    /// Stations offered before the user types anything.
    static let popularIDs = [
        "tokyo", "shin-osaka", "kyoto", "nagoya", "shinagawa", "sendai", "hakata", "shin-yokohama",
        "omiya", "kanazawa", "hiroshima", "niigata",
    ]

    // MARK: Raw data

    /// id, English, kanji, hiragana, major.
    private typealias Row = (id: String, en: String, ja: String, kana: String, major: Bool)

    private static let rows: [Row] = [
        // Tōkaidō
        ("tokyo", "Tokyo", "東京", "とうきょう", true),
        ("shinagawa", "Shinagawa", "品川", "しながわ", true),
        ("shin-yokohama", "Shin-Yokohama", "新横浜", "しんよこはま", true),
        ("odawara", "Odawara", "小田原", "おだわら", false),
        ("atami", "Atami", "熱海", "あたみ", false),
        ("mishima", "Mishima", "三島", "みしま", false),
        ("shin-fuji", "Shin-Fuji", "新富士", "しんふじ", false),
        ("shizuoka", "Shizuoka", "静岡", "しずおか", true),
        ("kakegawa", "Kakegawa", "掛川", "かけがわ", false),
        ("hamamatsu", "Hamamatsu", "浜松", "はままつ", true),
        ("toyohashi", "Toyohashi", "豊橋", "とよはし", false),
        ("mikawa-anjo", "Mikawa-Anjō", "三河安城", "みかわあんじょう", false),
        ("nagoya", "Nagoya", "名古屋", "なごや", true),
        ("gifu-hashima", "Gifu-Hashima", "岐阜羽島", "ぎふはしま", false),
        ("maibara", "Maibara", "米原", "まいばら", false),
        ("kyoto", "Kyōto", "京都", "きょうと", true),
        ("shin-osaka", "Shin-Ōsaka", "新大阪", "しんおおさか", true),
        // San'yō
        ("shin-kobe", "Shin-Kōbe", "新神戸", "しんこうべ", true),
        ("nishi-akashi", "Nishi-Akashi", "西明石", "にしあかし", false),
        ("himeji", "Himeji", "姫路", "ひめじ", true),
        ("aioi", "Aioi", "相生", "あいおい", false),
        ("okayama", "Okayama", "岡山", "おかやま", true),
        ("shin-kurashiki", "Shin-Kurashiki", "新倉敷", "しんくらしき", false),
        ("fukuyama", "Fukuyama", "福山", "ふくやま", true),
        ("shin-onomichi", "Shin-Onomichi", "新尾道", "しんおのみち", false),
        ("mihara", "Mihara", "三原", "みはら", false),
        ("higashi-hiroshima", "Higashi-Hiroshima", "東広島", "ひがしひろしま", false),
        ("hiroshima", "Hiroshima", "広島", "ひろしま", true),
        ("shin-iwakuni", "Shin-Iwakuni", "新岩国", "しんいわくに", false),
        ("tokuyama", "Tokuyama", "徳山", "とくやま", false),
        ("shin-yamaguchi", "Shin-Yamaguchi", "新山口", "しんやまぐち", false),
        ("asa", "Asa", "厚狭", "あさ", false),
        ("shin-shimonoseki", "Shin-Shimonoseki", "新下関", "しんしものせき", false),
        ("kokura", "Kokura", "小倉", "こくら", true),
        ("hakata", "Hakata", "博多", "はかた", true),
        // Kyūshū
        ("shin-tosu", "Shin-Tosu", "新鳥栖", "しんとす", false),
        ("kurume", "Kurume", "久留米", "くるめ", false),
        ("chikugo-funagoya", "Chikugo-Funagoya", "筑後船小屋", "ちくごふなごや", false),
        ("shin-omuta", "Shin-Ōmuta", "新大牟田", "しんおおむた", false),
        ("shin-tamana", "Shin-Tamana", "新玉名", "しんたまな", false),
        ("kumamoto", "Kumamoto", "熊本", "くまもと", true),
        ("shin-yatsushiro", "Shin-Yatsushiro", "新八代", "しんやつしろ", false),
        ("shin-minamata", "Shin-Minamata", "新水俣", "しんみなまた", false),
        ("izumi", "Izumi", "出水", "いずみ", false),
        // 川内 is read "Sendai" too; the city name tells it apart from Sendai (Miyagi).
        ("sendai-kagoshima", "Sendai (Kagoshima)", "川内", "せんだい", false),
        ("kagoshima-chuo", "Kagoshima-Chūō", "鹿児島中央", "かごしまちゅうおう", true),
        // Nishi-Kyūshū
        ("takeo-onsen", "Takeo-Onsen", "武雄温泉", "たけおおんせん", false),
        ("ureshino-onsen", "Ureshino-Onsen", "嬉野温泉", "うれしのおんせん", false),
        ("shin-omura", "Shin-Ōmura", "新大村", "しんおおむら", false),
        ("isahaya", "Isahaya", "諫早", "いさはや", false),
        ("nagasaki", "Nagasaki", "長崎", "ながさき", true),
        // Tōhoku
        ("ueno", "Ueno", "上野", "うえの", true),
        ("omiya", "Ōmiya", "大宮", "おおみや", true),
        ("oyama", "Oyama", "小山", "おやま", false),
        ("utsunomiya", "Utsunomiya", "宇都宮", "うつのみや", true),
        ("nasushiobara", "Nasushiobara", "那須塩原", "なすしおばら", false),
        ("shin-shirakawa", "Shin-Shirakawa", "新白河", "しんしらかわ", false),
        ("koriyama", "Kōriyama", "郡山", "こおりやま", true),
        ("fukushima", "Fukushima", "福島", "ふくしま", true),
        ("shiroishi-zao", "Shiroishi-Zaō", "白石蔵王", "しろいしざおう", false),
        ("sendai", "Sendai", "仙台", "せんだい", true),
        ("furukawa", "Furukawa", "古川", "ふるかわ", false),
        ("kurikoma-kogen", "Kurikoma-Kōgen", "くりこま高原", "くりこまこうげん", false),
        ("ichinoseki", "Ichinoseki", "一ノ関", "いちのせき", false),
        ("mizusawa-esashi", "Mizusawa-Esashi", "水沢江刺", "みずさわえさし", false),
        ("kitakami", "Kitakami", "北上", "きたかみ", false),
        ("shin-hanamaki", "Shin-Hanamaki", "新花巻", "しんはなまき", false),
        ("morioka", "Morioka", "盛岡", "もりおか", true),
        ("iwate-numakunai", "Iwate-Numakunai", "いわて沼宮内", "いわてぬまくない", false),
        ("ninohe", "Ninohe", "二戸", "にのへ", false),
        ("hachinohe", "Hachinohe", "八戸", "はちのへ", true),
        ("shichinohe-towada", "Shichinohe-Towada", "七戸十和田", "しちのへとわだ", false),
        ("shin-aomori", "Shin-Aomori", "新青森", "しんあおもり", true),
        // Hokkaidō
        ("okutsugaru-imabetsu", "Okutsugaru-Imabetsu", "奥津軽いまべつ", "おくつがるいまべつ", false),
        ("kikonai", "Kikonai", "木古内", "きこない", false),
        ("shin-hakodate-hokuto", "Shin-Hakodate-Hokuto", "新函館北斗", "しんはこだてほくと", true),
        // Yamagata (mini-shinkansen, Fukushima–Shinjō)
        ("yonezawa", "Yonezawa", "米沢", "よねざわ", true),
        ("takahata", "Takahata", "高畠", "たかはた", false),
        ("akayu", "Akayu", "赤湯", "あかゆ", false),
        ("kaminoyama-onsen", "Kaminoyama-Onsen", "かみのやま温泉", "かみのやまおんせん", false),
        ("yamagata", "Yamagata", "山形", "やまがた", true),
        ("tendo", "Tendō", "天童", "てんどう", false),
        ("sakurambo-higashine", "Sakurambo-Higashine", "さくらんぼ東根", "さくらんぼひがしね", false),
        ("murayama", "Murayama", "村山", "むらやま", false),
        ("oishida", "Ōishida", "大石田", "おおいしだ", false),
        ("shinjo", "Shinjō", "新庄", "しんじょう", true),
        // Akita (mini-shinkansen, Morioka–Akita)
        ("shizukuishi", "Shizukuishi", "雫石", "しずくいし", false),
        ("tazawako", "Tazawako", "田沢湖", "たざわこ", false),
        ("kakunodate", "Kakunodate", "角館", "かくのだて", false),
        ("omagari", "Ōmagari", "大曲", "おおまがり", false),
        ("akita", "Akita", "秋田", "あきた", true),
        // Jōetsu (and the Gala-Yuzawa branch)
        ("kumagaya", "Kumagaya", "熊谷", "くまがや", false),
        ("honjo-waseda", "Honjō-Waseda", "本庄早稲田", "ほんじょうわせだ", false),
        ("takasaki", "Takasaki", "高崎", "たかさき", true),
        ("jomo-kogen", "Jōmō-Kōgen", "上毛高原", "じょうもうこうげん", false),
        ("echigo-yuzawa", "Echigo-Yuzawa", "越後湯沢", "えちごゆざわ", true),
        ("gala-yuzawa", "Gala-Yuzawa", "ガーラ湯沢", "がーらゆざわ", false),
        ("urasa", "Urasa", "浦佐", "うらさ", false),
        ("nagaoka", "Nagaoka", "長岡", "ながおか", true),
        ("tsubame-sanjo", "Tsubame-Sanjō", "燕三条", "つばめさんじょう", false),
        ("niigata", "Niigata", "新潟", "にいがた", true),
        // Hokuriku (Takasaki–Tsuruga)
        ("annaka-haruna", "Annaka-Haruna", "安中榛名", "あんなかはるな", false),
        ("karuizawa", "Karuizawa", "軽井沢", "かるいざわ", true),
        ("sakudaira", "Sakudaira", "佐久平", "さくだいら", false),
        ("ueda", "Ueda", "上田", "うえだ", false),
        ("nagano", "Nagano", "長野", "ながの", true),
        ("iiyama", "Iiyama", "飯山", "いいやま", false),
        ("joetsumyoko", "Jōetsumyōkō", "上越妙高", "じょうえつみょうこう", false),
        ("itoigawa", "Itoigawa", "糸魚川", "いといがわ", false),
        ("kurobe-unazukionsen", "Kurobe-Unazukionsen", "黒部宇奈月温泉", "くろべうなづきおんせん", false),
        ("toyama", "Toyama", "富山", "とやま", true),
        ("shin-takaoka", "Shin-Takaoka", "新高岡", "しんたかおか", false),
        ("kanazawa", "Kanazawa", "金沢", "かなざわ", true),
        ("komatsu", "Komatsu", "小松", "こまつ", false),
        ("kagaonsen", "Kagaonsen", "加賀温泉", "かがおんせん", false),
        ("awaraonsen", "Awaraonsen", "芦原温泉", "あわらおんせん", false),
        ("fukui", "Fukui", "福井", "ふくい", true),
        ("echizen-takefu", "Echizen-Takefu", "越前たけふ", "えちぜんたけふ", false),
        ("tsuruga", "Tsuruga", "敦賀", "つるが", true),
    ]

    /// Each line's own track, in order from its Tokyo/southern end.
    /// The Gala-Yuzawa branch (winter only) leaves the Jōetsu line at Echigo-Yuzawa; it is
    /// listed right after it.
    private static let ownTrackSequences: [ShinkansenLine: [String]] = [
        .tokaido: ["tokyo", "shinagawa", "shin-yokohama", "odawara", "atami", "mishima", "shin-fuji",
                   "shizuoka", "kakegawa", "hamamatsu", "toyohashi", "mikawa-anjo", "nagoya",
                   "gifu-hashima", "maibara", "kyoto", "shin-osaka"],
        .sanyo: ["shin-osaka", "shin-kobe", "nishi-akashi", "himeji", "aioi", "okayama", "shin-kurashiki",
                 "fukuyama", "shin-onomichi", "mihara", "higashi-hiroshima", "hiroshima", "shin-iwakuni",
                 "tokuyama", "shin-yamaguchi", "asa", "shin-shimonoseki", "kokura", "hakata"],
        .kyushu: ["hakata", "shin-tosu", "kurume", "chikugo-funagoya", "shin-omuta", "shin-tamana", "kumamoto",
                  "shin-yatsushiro", "shin-minamata", "izumi", "sendai-kagoshima", "kagoshima-chuo"],
        .nishiKyushu: ["takeo-onsen", "ureshino-onsen", "shin-omura", "isahaya", "nagasaki"],
        .tohoku: ["tokyo", "ueno", "omiya", "oyama", "utsunomiya", "nasushiobara", "shin-shirakawa", "koriyama",
                  "fukushima", "shiroishi-zao", "sendai", "furukawa", "kurikoma-kogen", "ichinoseki",
                  "mizusawa-esashi", "kitakami", "shin-hanamaki", "morioka", "iwate-numakunai", "ninohe",
                  "hachinohe", "shichinohe-towada", "shin-aomori"],
        .hokkaido: ["shin-aomori", "okutsugaru-imabetsu", "kikonai", "shin-hakodate-hokuto"],
        .yamagata: ["fukushima", "yonezawa", "takahata", "akayu", "kaminoyama-onsen", "yamagata", "tendo",
                    "sakurambo-higashine", "murayama", "oishida", "shinjo"],
        .akita: ["morioka", "shizukuishi", "tazawako", "kakunodate", "omagari", "akita"],
        .joetsu: ["omiya", "kumagaya", "honjo-waseda", "takasaki", "jomo-kogen", "echigo-yuzawa", "gala-yuzawa",
                  "urasa", "nagaoka", "tsubame-sanjo", "niigata"],
        .hokuriku: ["takasaki", "annaka-haruna", "karuizawa", "sakudaira", "ueda", "nagano", "iiyama",
                    "joetsumyoko", "itoigawa", "kurobe-unazukionsen", "toyama", "shin-takaoka", "kanazawa",
                    "komatsu", "kagaonsen", "awaraonsen", "fukui", "echizen-takefu", "tsuruga"],
    ]

    /// Stops before the own track where the line's named trains board (through-running).
    private static let throughPrefixes: [ShinkansenLine: [String]] = [
        .yamagata: ["tokyo", "ueno", "omiya"],
        .akita: ["tokyo", "ueno", "omiya", "sendai"],
        .joetsu: ["tokyo", "ueno"],
        .hokuriku: ["tokyo", "ueno", "omiya", "kumagaya", "honjo-waseda"],
    ]

    /// Line order used to sort a station's lines (busiest first).
    static let linePriority: [ShinkansenLine] = [
        .tokaido, .tohoku, .sanyo, .hokuriku, .joetsu, .kyushu, .yamagata, .akita, .hokkaido, .nishiKyushu,
    ]

    static let sequences: [ShinkansenLine: [String]] = {
        var result: [ShinkansenLine: [String]] = [:]
        for line in ShinkansenLine.allCases {
            result[line] = (throughPrefixes[line] ?? []) + (ownTrackSequences[line] ?? [])
        }
        return result
    }()

    private static let ownTrack: [ShinkansenLine: Set<String>] = ownTrackSequences.mapValues(Set.init)

    private static let byID: [String: ShinkansenStation] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    private static func build() -> [ShinkansenStation] {
        rows.map { row in
            var order: [ShinkansenLine: Int] = [:]
            for line in ShinkansenLine.allCases {
                if let index = sequences[line]?.firstIndex(of: row.id) { order[line] = index }
            }
            let rank = { (line: ShinkansenLine) -> Int in
                let own = isOwnTrack(row.id, line) ? 0 : 100
                return own + (linePriority.firstIndex(of: line) ?? 99)
            }
            let lines = order.keys.sorted { rank($0) < rank($1) }
            return ShinkansenStation(id: row.id, nameEn: row.en, nameJa: row.ja, kana: row.kana,
                                     lines: lines, order: order, isMajor: row.major)
        }
    }
}

// MARK: - Search

extension StationCatalog {
    /// How well a station matched a query. Higher is better.
    enum MatchKind: Int, Sendable, Comparable {
        case fuzzy = 1, substring, wordPrefix, prefix, exact

        static func < (lhs: MatchKind, rhs: MatchKind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Ranked autocomplete. Matches English with or without macrons, hyphens, spaces or
    /// long vowels ("shin osaka", "shinosaka", "Shin-Ōsaka", "toukyou"), romaji prefixes,
    /// kanji, hiragana and katakana readings, full-width input, and one-letter typos for
    /// queries of 4+ letters. Ranking: exact > prefix > word prefix > substring > typo,
    /// then major stations first, then by name. An empty query returns popular stations.
    static func search(_ query: String, limit: Int = 8) -> [ShinkansenStation] {
        guard limit > 0 else { return [] }
        let q = SearchKey.query(query)
        if q.isEmpty {
            return Array(popularIDs.compactMap { byID[$0] }.prefix(limit))
        }
        var scored: [(station: ShinkansenStation, kind: MatchKind, index: Int)] = []
        for (index, station) in all.enumerated() {
            if let kind = matchKind(q, keys[index]) { scored.append((station, kind, index)) }
        }
        scored.sort { a, b in
            if a.kind != b.kind { return a.kind > b.kind }
            if a.station.isMajor != b.station.isMajor { return a.station.isMajor }
            if a.station.nameEn != b.station.nameEn { return a.station.nameEn < b.station.nameEn }
            return a.index < b.index
        }
        return scored.prefix(limit).map(\.station)
    }

    /// How `query` matches `station`, or nil.
    static func matchKind(_ query: String, _ station: ShinkansenStation) -> MatchKind? {
        let q = SearchKey.query(query)
        guard !q.isEmpty, let index = all.firstIndex(where: { $0.id == station.id }) else { return nil }
        return matchKind(q, keys[index])
    }

    /// Resolves free text (e.g. an old plan's `departureStation`, or a ticket's station) to
    /// a station. Only confident answers: an exact name, reading or slug match (a single
    /// typo is forgiven for names of 5+ letters when it points at one station).
    static func match(name: String) -> ShinkansenStation? {
        let q = SearchKey.query(name)
        guard !q.isEmpty else { return nil }
        let results = search(name, limit: 3)
        guard let top = results.first, let kind = matchKind(q, keys[indexOf(top)]) else { return nil }
        if kind == .exact { return top }
        if kind == .fuzzy, q.latin.count >= 5 {
            let fuzzy = results.filter { matchKind(q, keys[indexOf($0)]) == .fuzzy }
            return fuzzy.count == 1 ? top : nil
        }
        return nil
    }

    private static func indexOf(_ station: ShinkansenStation) -> Int {
        all.firstIndex { $0.id == station.id } ?? 0
    }

    // MARK: Keys

    private static let keys: [SearchKey] = all.map(SearchKey.init(station:))

    private static func matchKind(_ q: SearchKey.Query, _ key: SearchKey) -> MatchKind? {
        var best: MatchKind?
        func consider(_ kind: MatchKind?) {
            guard let kind else { return }
            if best == nil || kind > best! { best = kind }
        }
        if !q.latin.isEmpty {
            consider(latinMatch(q.latin, key))
        }
        if !q.japanese.isEmpty {
            consider(textMatch(q.japanese, key.japanese, words: []))
            consider(textMatch(q.japanese, key.kana, words: []))
        }
        return best
    }

    private static func latinMatch(_ q: String, _ key: SearchKey) -> MatchKind? {
        if let kind = textMatch(q, key.latin, words: key.words) { return kind }
        if let kind = textMatch(q, key.slug, words: []), kind >= .prefix { return kind }
        if q.count >= 4, Fuzzy.withinOne(q, key.latin) { return .fuzzy }
        return nil
    }

    private static func textMatch(_ q: String, _ candidate: String, words: [String]) -> MatchKind? {
        guard !candidate.isEmpty else { return nil }
        if candidate == q { return .exact }
        if candidate.hasPrefix(q) { return .prefix }
        if words.dropFirst().contains(where: { $0.hasPrefix(q) }) { return .wordPrefix }
        if candidate.contains(q) { return .substring }
        return nil
    }
}

// MARK: - Normalization

/// Normalized forms of a station's names, and of a query.
struct SearchKey: Sendable {
    /// English: lowercase, no macrons, no spaces/hyphens, long vowels collapsed.
    var latin: String
    /// Each word of the English name in the same form (for word-prefix matches).
    var words: [String]
    /// Slug in the same form.
    var slug: String
    /// Kanji name with katakana folded to hiragana.
    var japanese: String
    /// Hiragana reading.
    var kana: String

    init(station: ShinkansenStation) {
        let wordList = SearchKey.words(station.nameEn)
        latin = SearchKey.collapse(wordList.joined())
        words = wordList.map(SearchKey.collapse)
        slug = SearchKey.collapse(SearchKey.words(station.id).joined())
        japanese = SearchKey.foldJapanese(station.nameJa)
        kana = SearchKey.foldJapanese(station.kana)
    }

    struct Query: Sendable {
        var latin: String
        var japanese: String
        var isEmpty: Bool { latin.isEmpty && japanese.isEmpty }
    }

    static func query(_ raw: String) -> Query {
        var text = foldJapanese(foldWidth(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in ["駅", "えき"] where text.hasSuffix(suffix) && text.count > suffix.count {
            text.removeLast(suffix.count)
        }
        var wordList = words(text)
        if wordList.count > 1, let last = wordList.last, ["station", "sta", "eki"].contains(last) {
            wordList.removeLast()
        }
        let latin = collapse(wordList.joined())
        let japanese = String(String.UnicodeScalarView(
            text.unicodeScalars.filter { $0.value >= 0x3040 }
        ))
        return Query(latin: latin, japanese: japanese)
    }

    /// Lowercased ASCII words: macrons folded, split on anything that isn't a letter or digit.
    static func words(_ text: String) -> [String] {
        let folded = foldWidth(text).lowercased()
        var scalars = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if let plain = macrons[scalar] {
                scalars.append(plain)
            } else if isLatinOrDigit(scalar) {
                scalars.append(scalar)
            } else if scalar == "'" || scalar == "’" {
                continue // San'yō → sanyo
            } else if scalar.value < 0x3000 {
                scalars.append(" ")
            }
        }
        return String(scalars).split(separator: " ").map(String.init)
    }

    /// Collapses long-vowel spellings so "toukyou", "tookyoo", "tohkyoh" and "tokyo" agree.
    static func collapse(_ word: String) -> String {
        var result = word
        for (long, short) in [("ou", "o"), ("oo", "o"), ("oh", "o"), ("uu", "u")] {
            result = result.replacingOccurrences(of: long, with: short)
        }
        return result
    }

    /// Full-width ASCII → ASCII, ideographic space → space.
    static func foldWidth(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xFF01...0xFF5E:
                if let ascii = Unicode.Scalar(scalar.value - 0xFEE0) { scalars.append(ascii) }
            case 0x3000:
                scalars.append(" ")
            case 0x2010...0x2015, 0x2212, 0x30FB:
                scalars.append("-")
            default:
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// Katakana → hiragana (ー is kept), full-width folded.
    static func foldJapanese(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in foldWidth(text).unicodeScalars {
            if (0x30A1...0x30F6).contains(scalar.value), let hira = Unicode.Scalar(scalar.value - 0x60) {
                scalars.append(hira)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    private static func isLatinOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
    }

    private static let macrons: [Unicode.Scalar: Unicode.Scalar] = [
        "ā": "a", "ē": "e", "ī": "i", "ō": "o", "ū": "u", "â": "a", "ê": "e", "î": "i", "ô": "o", "û": "u",
        "Ā": "a", "Ē": "e", "Ī": "i", "Ō": "o", "Ū": "u", "Â": "a", "Ê": "e", "Î": "i", "Ô": "o", "Û": "u",
    ]
}

// MARK: - Fuzzy

enum Fuzzy {
    /// Optimal-string-alignment distance (insert, delete, substitute, swap neighbours).
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }

    /// True when `query` is one edit away from `candidate` or from one of its prefixes
    /// (so a typo while still typing, like "kanazw", still finds Kanazawa).
    static func withinOne(_ query: String, _ candidate: String) -> Bool {
        let count = query.count
        for length in max(1, count - 1)...(count + 1) where length <= candidate.count {
            if distance(query, String(candidate.prefix(length))) <= 1 { return true }
        }
        return false
    }
}
