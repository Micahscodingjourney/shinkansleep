//
//  StationCatalog.swift
//  Shinkansleep — Core
//
//  Every Shinkansen station, plus the main stations of the Tokyo-area commuter lines
//  (JR East, Tokyo Metro, Toei, Yokohama–Tokyo private lines), with English, kanji and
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

/// A station (Shinkansen or Tokyo-area commuter line).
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
        "tokyo", "shinjuku", "shibuya", "yokohama", "shin-osaka", "shinagawa", "kyoto", "nagoya", "sendai",
        "ikebukuro", "hakata", "shin-yokohama", "omiya", "kanazawa", "hiroshima", "niigata",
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
        // Tokyo area: JR East commuter lines, Tokyo Metro, Toei and the Yokohama–Tokyo private lines
        ("kanda", "Kanda", "神田", "かんだ", false),
        ("akihabara", "Akihabara", "秋葉原", "あきはばら", true),
        ("okachimachi", "Okachimachi", "御徒町", "おかちまち", false),
        ("uguisudani", "Uguisudani", "鶯谷", "うぐいすだに", false),
        ("nippori", "Nippori", "日暮里", "にっぽり", true),
        ("nishi-nippori", "Nishi-Nippori", "西日暮里", "にしにっぽり", false),
        ("tabata", "Tabata", "田端", "たばた", false),
        ("komagome", "Komagome", "駒込", "こまごめ", false),
        ("sugamo", "Sugamo", "巣鴨", "すがも", false),
        ("otsuka", "Ōtsuka", "大塚", "おおつか", false),
        ("ikebukuro", "Ikebukuro", "池袋", "いけぶくろ", true),
        ("mejiro", "Mejiro", "目白", "めじろ", false),
        ("takadanobaba", "Takadanobaba", "高田馬場", "たかだのばば", true),
        ("shin-okubo", "Shin-Ōkubo", "新大久保", "しんおおくぼ", false),
        ("shinjuku", "Shinjuku", "新宿", "しんじゅく", true),
        ("yoyogi", "Yoyogi", "代々木", "よよぎ", false),
        ("harajuku", "Harajuku", "原宿", "はらじゅく", false),
        ("shibuya", "Shibuya", "渋谷", "しぶや", true),
        ("ebisu", "Ebisu", "恵比寿", "えびす", false),
        ("meguro", "Meguro", "目黒", "めぐろ", true),
        ("gotanda", "Gotanda", "五反田", "ごたんだ", false),
        ("osaki", "Ōsaki", "大崎", "おおさき", false),
        ("takanawa-gateway", "Takanawa Gateway", "高輪ゲートウェイ", "たかなわげーとうぇい", false),
        ("tamachi", "Tamachi", "田町", "たまち", false),
        ("hamamatsucho", "Hamamatsuchō", "浜松町", "はままつちょう", false),
        ("shimbashi", "Shimbashi", "新橋", "しんばし", true),
        ("yurakucho", "Yūrakuchō", "有楽町", "ゆうらくちょう", false),
        ("saitama-shintoshin", "Saitama-Shintoshin", "さいたま新都心", "さいたましんとしん", false),
        ("urawa", "Urawa", "浦和", "うらわ", true),
        ("minami-urawa", "Minami-Urawa", "南浦和", "みなみうらわ", false),
        ("kawaguchi", "Kawaguchi", "川口", "かわぐち", false),
        ("akabane", "Akabane", "赤羽", "あかばね", true),
        ("oji", "Ōji", "王子", "おうじ", false),
        ("oimachi", "Ōimachi", "大井町", "おおいまち", false),
        ("kamata", "Kamata", "蒲田", "かまた", false),
        ("kawasaki", "Kawasaki", "川崎", "かわさき", true),
        ("tsurumi", "Tsurumi", "鶴見", "つるみ", false),
        ("higashi-kanagawa", "Higashi-Kanagawa", "東神奈川", "ひがしかながわ", false),
        ("yokohama", "Yokohama", "横浜", "よこはま", true),
        ("sakuragicho", "Sakuragichō", "桜木町", "さくらぎちょう", false),
        ("kannai", "Kannai", "関内", "かんない", false),
        ("ishikawacho", "Ishikawachō", "石川町", "いしかわちょう", false),
        ("isogo", "Isogo", "磯子", "いそご", false),
        ("hongodai", "Hongōdai", "本郷台", "ほんごうだい", false),
        ("ofuna", "Ōfuna", "大船", "おおふな", true),
        ("kuki", "Kuki", "久喜", "くき", false),
        ("koga", "Koga", "古河", "こが", false),
        ("ageo", "Ageo", "上尾", "あげお", false),
        ("okegawa", "Okegawa", "桶川", "おけがわ", false),
        ("konosu", "Kōnosu", "鴻巣", "こうのす", false),
        ("honjo", "Honjō", "本庄", "ほんじょう", false),
        ("totsuka", "Totsuka", "戸塚", "とつか", true),
        ("fujisawa", "Fujisawa", "藤沢", "ふじさわ", true),
        ("chigasaki", "Chigasaki", "茅ケ崎", "ちがさき", false),
        ("hiratsuka", "Hiratsuka", "平塚", "ひらつか", false),
        ("nishi-oi", "Nishi-Ōi", "西大井", "にしおおい", false),
        ("musashi-kosugi", "Musashi-Kosugi", "武蔵小杉", "むさしこすぎ", true),
        ("shin-kawasaki", "Shin-Kawasaki", "新川崎", "しんかわさき", false),
        ("hodogaya", "Hodogaya", "保土ケ谷", "ほどがや", false),
        ("higashi-totsuka", "Higashi-Totsuka", "東戸塚", "ひがしとつか", false),
        ("kamakura", "Kamakura", "鎌倉", "かまくら", true),
        ("zushi", "Zushi", "逗子", "ずし", false),
        ("yokosuka", "Yokosuka", "横須賀", "よこすか", false),
        ("kurihama", "Kurihama", "久里浜", "くりはま", false),
        ("musashi-urawa", "Musashi-Urawa", "武蔵浦和", "むさしうらわ", false),
        ("itabashi", "Itabashi", "板橋", "いたばし", false),
        ("ochanomizu", "Ochanomizu", "御茶ノ水", "おちゃのみず", true),
        ("yotsuya", "Yotsuya", "四ツ谷", "よつや", false),
        ("nakano", "Nakano", "中野", "なかの", true),
        ("koenji", "Kōenji", "高円寺", "こうえんじ", false),
        ("asagaya", "Asagaya", "阿佐ケ谷", "あさがや", false),
        ("ogikubo", "Ogikubo", "荻窪", "おぎくぼ", false),
        ("nishi-ogikubo", "Nishi-Ogikubo", "西荻窪", "にしおぎくぼ", false),
        ("kichijoji", "Kichijōji", "吉祥寺", "きちじょうじ", true),
        ("mitaka", "Mitaka", "三鷹", "みたか", false),
        ("musashi-sakai", "Musashi-Sakai", "武蔵境", "むさしさかい", false),
        ("kokubunji", "Kokubunji", "国分寺", "こくぶんじ", false),
        ("tachikawa", "Tachikawa", "立川", "たちかわ", true),
        ("hachioji", "Hachiōji", "八王子", "はちおうじ", true),
        ("takao", "Takao", "高尾", "たかお", false),
        ("higashi-nakano", "Higashi-Nakano", "東中野", "ひがしなかの", false),
        ("okubo", "Ōkubo", "大久保", "おおくぼ", false),
        ("sendagaya", "Sendagaya", "千駄ケ谷", "せんだがや", false),
        ("shinanomachi", "Shinanomachi", "信濃町", "しなのまち", false),
        ("ichigaya", "Ichigaya", "市ケ谷", "いちがや", false),
        ("iidabashi", "Iidabashi", "飯田橋", "いいだばし", true),
        ("suidobashi", "Suidōbashi", "水道橋", "すいどうばし", false),
        ("asakusabashi", "Asakusabashi", "浅草橋", "あさくさばし", false),
        ("ryogoku", "Ryōgoku", "両国", "りょうごく", false),
        ("kinshicho", "Kinshichō", "錦糸町", "きんしちょう", true),
        ("kameido", "Kameido", "亀戸", "かめいど", false),
        ("shin-koiwa", "Shin-Koiwa", "新小岩", "しんこいわ", false),
        ("koiwa", "Koiwa", "小岩", "こいわ", false),
        ("ichikawa", "Ichikawa", "市川", "いちかわ", false),
        ("motoyawata", "Motoyawata", "本八幡", "もとやわた", false),
        ("nishi-funabashi", "Nishi-Funabashi", "西船橋", "にしふなばし", true),
        ("funabashi", "Funabashi", "船橋", "ふなばし", true),
        ("tsudanuma", "Tsudanuma", "津田沼", "つだぬま", false),
        ("inage", "Inage", "稲毛", "いなげ", false),
        ("chiba", "Chiba", "千葉", "ちば", true),
        ("shin-nihombashi", "Shin-Nihombashi", "新日本橋", "しんにほんばし", false),
        ("bakurocho", "Bakurochō", "馬喰町", "ばくろちょう", false),
        ("hatchobori", "Hatchōbori", "八丁堀", "はっちょうぼり", false),
        ("shiomi", "Shiomi", "潮見", "しおみ", false),
        ("shin-kiba", "Shin-Kiba", "新木場", "しんきば", false),
        ("kasai-rinkai-koen", "Kasai-Rinkai-Kōen", "葛西臨海公園", "かさいりんかいこうえん", false),
        ("maihama", "Maihama", "舞浜", "まいはま", true),
        ("shin-urayasu", "Shin-Urayasu", "新浦安", "しんうらやす", false),
        ("minami-funabashi", "Minami-Funabashi", "南船橋", "みなみふなばし", false),
        ("kaihimmakuhari", "Kaihimmakuhari", "海浜幕張", "かいひんまくはり", false),
        ("soga", "Soga", "蘇我", "そが", false),
        ("fuchuhommachi", "Fuchūhommachi", "府中本町", "ふちゅうほんまち", false),
        ("nishi-kokubunji", "Nishi-Kokubunji", "西国分寺", "にしこくぶんじ", false),
        ("shin-akitsu", "Shin-Akitsu", "新秋津", "しんあきつ", false),
        ("minami-koshigaya", "Minami-Koshigaya", "南越谷", "みなみこしがや", false),
        ("shin-matsudo", "Shin-Matsudo", "新松戸", "しんまつど", false),
        ("musashi-mizonokuchi", "Musashi-Mizonokuchi", "武蔵溝ノ口", "むさしみぞのくち", false),
        ("noborito", "Noborito", "登戸", "のぼりと", false),
        ("bubaigawara", "Bubaigawara", "分倍河原", "ぶばいがわら", false),
        ("kikuna", "Kikuna", "菊名", "きくな", false),
        ("nagatsuta", "Nagatsuta", "長津田", "ながつた", false),
        ("machida", "Machida", "町田", "まちだ", true),
        ("sagamihara", "Sagamihara", "相模原", "さがみはら", false),
        ("hashimoto", "Hashimoto", "橋本", "はしもと", false),
        ("kita-senju", "Kita-Senju", "北千住", "きたせんじゅ", true),
        ("matsudo", "Matsudo", "松戸", "まつど", false),
        ("kashiwa", "Kashiwa", "柏", "かしわ", true),
        ("abiko", "Abiko", "我孫子", "あびこ", false),
        ("toride", "Toride", "取手", "とりで", false),
        ("ayase", "Ayase", "綾瀬", "あやせ", false),
        ("kanamachi", "Kanamachi", "金町", "かなまち", false),
        ("tennozu-isle", "Tennōzu Isle", "天王洲アイル", "てんのうずあいる", false),
        ("haneda-airport-t1-t2", "Haneda Airport Terminal 1·2", "羽田空港第一第二ターミナル", "はねだくうこうだいいちだいにたーみなる", true),
        ("haneda-airport-t3", "Haneda Airport Terminal 3", "羽田空港第三ターミナル", "はねだくうこうだいさんたーみなる", false),
        ("omotesando", "Omotesandō", "表参道", "おもてさんどう", true),
        ("gaiemmae", "Gaiemmae", "外苑前", "がいえんまえ", false),
        ("aoyama-itchome", "Aoyama-itchōme", "青山一丁目", "あおやまいっちょうめ", false),
        ("akasaka-mitsuke", "Akasaka-mitsuke", "赤坂見附", "あかさかみつけ", false),
        ("tameike-sanno", "Tameike-sannō", "溜池山王", "ためいけさんのう", false),
        ("toranomon", "Toranomon", "虎ノ門", "とらのもん", false),
        ("ginza", "Ginza", "銀座", "ぎんざ", true),
        ("kyobashi", "Kyōbashi", "京橋", "きょうばし", false),
        ("nihombashi", "Nihombashi", "日本橋", "にほんばし", true),
        ("mitsukoshimae", "Mitsukoshimae", "三越前", "みつこしまえ", false),
        ("suehirocho", "Suehirochō", "末広町", "すえひろちょう", false),
        ("ueno-hirokoji", "Ueno-hirokōji", "上野広小路", "うえのひろこうじ", false),
        ("inaricho", "Inarichō", "稲荷町", "いなりちょう", false),
        ("tawaramachi", "Tawaramachi", "田原町", "たわらまち", false),
        ("asakusa", "Asakusa", "浅草", "あさくさ", true),
        ("shin-otsuka", "Shin-ōtsuka", "新大塚", "しんおおつか", false),
        ("myogadani", "Myōgadani", "茗荷谷", "みょうがだに", false),
        ("korakuen", "Kōrakuen", "後楽園", "こうらくえん", false),
        ("hongo-sanchome", "Hongō-sanchōme", "本郷三丁目", "ほんごうさんちょうめ", false),
        ("awajicho", "Awajichō", "淡路町", "あわじちょう", false),
        ("otemachi", "Ōtemachi", "大手町", "おおてまち", true),
        ("kasumigaseki", "Kasumigaseki", "霞ケ関", "かすみがせき", true),
        ("kokkai-gijidomae", "Kokkai-gijidō-mae", "国会議事堂前", "こっかいぎじどうまえ", false),
        ("yotsuya-sanchome", "Yotsuya-sanchōme", "四谷三丁目", "よつやさんちょうめ", false),
        ("shinjuku-gyoemmae", "Shinjuku-gyoemmae", "新宿御苑前", "しんじゅくぎょえんまえ", false),
        ("shinjuku-sanchome", "Shinjuku-sanchōme", "新宿三丁目", "しんじゅくさんちょうめ", false),
        ("nishi-shinjuku", "Nishi-shinjuku", "西新宿", "にししんじゅく", false),
        ("nakano-sakaue", "Nakano-sakaue", "中野坂上", "なかのさかうえ", false),
        ("minami-asagaya", "Minami-asagaya", "南阿佐ケ谷", "みなみあさがや", false),
        ("naka-meguro", "Naka-meguro", "中目黒", "なかめぐろ", true),
        ("hiroo", "Hiro-o", "広尾", "ひろお", false),
        ("roppongi", "Roppongi", "六本木", "ろっぽんぎ", true),
        ("kamiyacho", "Kamiyachō", "神谷町", "かみやちょう", false),
        ("hibiya", "Hibiya", "日比谷", "ひびや", false),
        ("higashi-ginza", "Higashi-ginza", "東銀座", "ひがしぎんざ", false),
        ("tsukiji", "Tsukiji", "築地", "つきじ", false),
        ("kayabacho", "Kayabachō", "茅場町", "かやばちょう", false),
        ("ningyocho", "Ningyōchō", "人形町", "にんぎょうちょう", false),
        ("naka-okachimachi", "Naka-okachimachi", "仲御徒町", "なかおかちまち", false),
        ("minami-senju", "Minami-senju", "南千住", "みなみせんじゅ", false),
        ("waseda", "Waseda", "早稲田", "わせだ", false),
        ("kagurazaka", "Kagurazaka", "神楽坂", "かぐらざか", false),
        ("kudanshita", "Kudanshita", "九段下", "くだんした", false),
        ("takebashi", "Takebashi", "竹橋", "たけばし", false),
        ("monzen-nakacho", "Monzen-nakachō", "門前仲町", "もんぜんなかちょう", false),
        ("kiba", "Kiba", "木場", "きば", false),
        ("toyocho", "Tōyōchō", "東陽町", "とうようちょう", false),
        ("nishi-kasai", "Nishi-kasai", "西葛西", "にしかさい", false),
        ("kasai", "Kasai", "葛西", "かさい", false),
        ("urayasu", "Urayasu", "浦安", "うらやす", false),
        ("gyotoku", "Gyōtoku", "行徳", "ぎょうとく", false),
        ("yoyogi-uehara", "Yoyogi-uehara", "代々木上原", "よよぎうえはら", false),
        ("yoyogi-koen", "Yoyogi-kōen", "代々木公園", "よよぎこうえん", false),
        ("meiji-jingumae", "Meiji-jingumae", "明治神宮前", "めいじじんぐうまえ", false),
        ("nogizaka", "Nogizaka", "乃木坂", "のぎざか", false),
        ("akasaka", "Akasaka", "赤坂", "あかさか", false),
        ("nijubashimae", "Nijūbashimae", "二重橋前", "にじゅうばしまえ", false),
        ("shin-ochanomizu", "Shin-ochanomizu", "新御茶ノ水", "しんおちゃのみず", false),
        ("yushima", "Yushima", "湯島", "ゆしま", false),
        ("nezu", "Nezu", "根津", "ねづ", false),
        ("sendagi", "Sendagi", "千駄木", "せんだぎ", false),
        ("machiya", "Machiya", "町屋", "まちや", false),
        ("wakoshi", "Wakōshi", "和光市", "わこうし", false),
        ("kotake-mukaihara", "Kotake-mukaihara", "小竹向原", "こたけむかいはら", false),
        ("higashi-ikebukuro", "Higashi-ikebukuro", "東池袋", "ひがしいけぶくろ", false),
        ("gokokuji", "Gokokuji", "護国寺", "ごこくじ", false),
        ("edogawabashi", "Edogawabashi", "江戸川橋", "えどがわばし", false),
        ("kojimachi", "Kōjimachi", "麹町", "こうじまち", false),
        ("nagatacho", "Nagatachō", "永田町", "ながたちょう", false),
        ("sakuradamon", "Sakuradamon", "桜田門", "さくらだもん", false),
        ("ginza-itchome", "Ginza-itchōme", "銀座一丁目", "ぎんざいっちょうめ", false),
        ("shintomicho", "Shintomichō", "新富町", "しんとみちょう", false),
        ("tsukishima", "Tsukishima", "月島", "つきしま", false),
        ("toyosu", "Toyosu", "豊洲", "とよす", true),
        ("tatsumi", "Tatsumi", "辰巳", "たつみ", false),
        ("hanzomon", "Hanzōmon", "半蔵門", "はんぞうもん", false),
        ("jimbocho", "Jimbōchō", "神保町", "じんぼうちょう", false),
        ("suitengumae", "Suitengūmae", "水天宮前", "すいてんぐうまえ", false),
        ("kiyosumi-shirakawa", "Kiyosumi-shirakawa", "清澄白河", "きよすみしらかわ", false),
        ("sumiyoshi", "Sumiyoshi", "住吉", "すみよし", false),
        ("oshiage", "Oshiage", "押上", "おしあげ", true),
        ("shirokanedai", "Shirokanedai", "白金台", "しろかねだい", false),
        ("shirokane-takanawa", "Shirokane-takanawa", "白金高輪", "しろかねたかなわ", false),
        ("azabu-juban", "Azabu-jūban", "麻布十番", "あざぶじゅうばん", false),
        ("roppongi-itchome", "Roppongi-itchōme", "六本木一丁目", "ろっぽんぎいっちょうめ", false),
        ("todaimae", "Tōdaimae", "東大前", "とうだいまえ", false),
        ("hon-komagome", "Hon-komagome", "本駒込", "ほんこまごめ", false),
        ("akabane-iwabuchi", "Akabane-iwabuchi", "赤羽岩淵", "あかばねいわぶち", false),
        ("zoshigaya", "Zōshigaya", "雑司が谷", "ぞうしがや", false),
        ("nishi-waseda", "Nishi-waseda", "西早稲田", "にしわせだ", false),
        ("higashi-shinjuku", "Higashi-shinjuku", "東新宿", "ひがししんじゅく", false),
        ("kita-sando", "Kita-sandō", "北参道", "きたさんどう", false),
        ("nishi-magome", "Nishi-magome", "西馬込", "にしまごめ", false),
        ("togoshi", "Togoshi", "戸越", "とごし", false),
        ("sengakuji", "Sengakuji", "泉岳寺", "せんがくじ", false),
        ("mita", "Mita", "三田", "みた", false),
        ("daimon", "Daimon", "大門", "だいもん", false),
        ("takaracho", "Takarachō", "宝町", "たからちょう", false),
        ("higashi-nihombashi", "Higashi-nihombashi", "東日本橋", "ひがしにほんばし", false),
        ("kuramae", "Kuramae", "蔵前", "くらまえ", false),
        ("onarimon", "Onarimon", "御成門", "おなりもん", false),
        ("uchisaiwaicho", "Uchisaiwaichō", "内幸町", "うちさいわいちょう", false),
        ("kasuga", "Kasuga", "春日", "かすが", false),
        ("hakusan", "Hakusan", "白山", "はくさん", false),
        ("nishi-sugamo", "Nishi-sugamo", "西巣鴨", "にしすがも", false),
        ("shin-itabashi", "Shin-itabashi", "新板橋", "しんいたばし", false),
        ("takashimadaira", "Takashimadaira", "高島平", "たかしまだいら", false),
        ("nishi-takashimadaira", "Nishi-takashimadaira", "西高島平", "にしたかしまだいら", false),
        ("akebonobashi", "Akebonobashi", "曙橋", "あけぼのばし", false),
        ("ogawamachi", "Ogawamachi", "小川町", "おがわまち", false),
        ("iwamotocho", "Iwamotochō", "岩本町", "いわもとちょう", false),
        ("bakuro-yokoyama", "Bakuro-yokoyama", "馬喰横山", "ばくろよこやま", false),
        ("hamacho", "Hamachō", "浜町", "はまちょう", false),
        ("morishita", "Morishita", "森下", "もりした", false),
        ("ojima", "Ōjima", "大島", "おおじま", false),
        ("funabori", "Funabori", "船堀", "ふなぼり", false),
        ("ichinoe", "Ichinoe", "一之江", "いちのえ", false),
        ("mizue", "Mizue", "瑞江", "みずえ", false),
        ("shinozaki", "Shinozaki", "篠崎", "しのざき", false),
        ("tochomae", "Tochōmae", "都庁前", "とちょうまえ", false),
        ("shinjuku-nishiguchi", "Shinjuku-nishiguchi", "新宿西口", "しんじゅくにしぐち", false),
        ("ushigome-kagurazaka", "Ushigome-kagurazaka", "牛込神楽坂", "うしごめかぐらざか", false),
        ("ueno-okachimachi", "Ueno-okachimachi", "上野御徒町", "うえのおかちまち", false),
        ("kachidoki", "Kachidoki", "勝どき", "かちどき", false),
        ("shiodome", "Shiodome", "汐留", "しおどめ", false),
        ("akabanebashi", "Akabanebashi", "赤羽橋", "あかばねばし", false),
        ("kokuritsu-kyogijo", "Kokuritsu-kyōgijō", "国立競技場", "こくりつきょうぎじょう", false),
        ("nerima", "Nerima", "練馬", "ねりま", false),
        ("hikarigaoka", "Hikarigaoka", "光が丘", "ひかりがおか", false),
        ("daikanyama", "Daikanyama", "代官山", "だいかんやま", false),
        ("yutenji", "Yūtenji", "祐天寺", "ゆうてんじ", false),
        ("gakugei-daigaku", "Gakugei-daigaku", "学芸大学", "がくげいだいがく", false),
        ("toritsu-daigaku", "Toritsu-daigaku", "都立大学", "とりつだいがく", false),
        ("jiyugaoka", "Jiyūgaoka", "自由が丘", "じゆうがおか", true),
        ("den-en-chofu", "Den-en-chōfu", "田園調布", "でんえんちょうふ", false),
        ("tamagawa", "Tamagawa", "多摩川", "たまがわ", false),
        ("motosumiyoshi", "Motosumiyoshi", "元住吉", "もとすみよし", false),
        ("hiyoshi", "Hiyoshi", "日吉", "ひよし", true),
        ("tsunashima", "Tsunashima", "綱島", "つなしま", false),
        ("okurayama", "Ōkurayama", "大倉山", "おおくらやま", false),
        ("myorenji", "Myōrenji", "妙蓮寺", "みょうれんじ", false),
        ("hakuraku", "Hakuraku", "白楽", "はくらく", false),
        ("tammachi", "Tammachi", "反町", "たんまち", false),
        ("fudomae", "Fudōmae", "不動前", "ふどうまえ", false),
        ("musashi-koyama", "Musashi-koyama", "武蔵小山", "むさしこやま", false),
        ("ookayama", "Ōokayama (Meguro)", "大岡山", "おおおかやま", false),
        ("shin-tsunashima", "Shin-tsunashima", "新綱島", "しんつなしま", false),
        ("ikejiri-ohashi", "Ikejiri-ōhashi", "池尻大橋", "いけじりおおはし", false),
        ("sangen-jaya", "Sangen-jaya", "三軒茶屋", "さんげんぢゃや", true),
        ("komazawa-daigaku", "Komazawa-daigaku", "駒沢大学", "こまざわだいがく", false),
        ("yoga", "Yōga", "用賀", "ようが", false),
        ("futako-tamagawa", "Futako-tamagawa", "二子玉川", "ふたこたまがわ", true),
        ("takatsu", "Takatsu", "高津", "たかつ", false),
        ("mizonokuchi", "Mizonokuchi", "溝の口", "みぞのくち", false),
        ("saginuma", "Saginuma", "鷺沼", "さぎぬま", false),
        ("tama-plaza", "Tama-plaza", "たまプラーザ", "たまぷらーざ", false),
        ("azamino", "Azamino", "あざみ野", "あざみの", false),
        ("aobadai", "Aobadai", "青葉台", "あおばだい", false),
        ("chuo-rinkan", "Chūō-rinkan", "中央林間", "ちゅうおうりんかん", false),
        ("kitashinagawa", "Kitashinagawa", "北品川", "きたしながわ", false),
        ("aomono-yokocho", "Aomono-yokochō", "青物横丁", "あおものよこちょう", false),
        ("heiwajima", "Heiwajima", "平和島", "へいわじま", false),
        ("keikyu-kamata", "Keikyū Kamata", "京急蒲田", "けいきゅうかまた", false),
        ("keikyu-kawasaki", "Keikyū Kawasaki", "京急川崎", "けいきゅうかわさき", false),
        ("kanagawa-shimmachi", "Kanagawa-shimmachi", "神奈川新町", "かながわしんまち", false),
        ("hinodecho", "Hinodechō", "日ノ出町", "ひのでちょう", false),
        ("kamiooka", "Kamiōoka", "上大岡", "かみおおおか", true),
        ("kanazawa-bunko", "Kanazawa-bunko", "金沢文庫", "かなざわぶんこ", false),
        ("kanazawa-hakkei", "Kanazawa-hakkei", "金沢八景", "かなざわはっけい", false),
        ("yokosuka-chuo", "Yokosuka-chūō", "横須賀中央", "よこすかちゅうおう", false),
        ("horinouchi", "Horinouchi", "堀ノ内", "ほりのうち", false),
        ("uraga", "Uraga", "浦賀", "うらが", false),
        ("shin-takashima", "Shin-takashima", "新高島", "しんたかしま", false),
        ("minatomirai", "Minatomirai", "みなとみらい", "みなとみらい", false),
        ("bashamichi", "Bashamichi", "馬車道", "ばしゃみち", false),
        ("nihon-odori", "Nihon-ōdōri", "日本大通り", "にほんおおどおり", false),
        ("motomachi-chukagai", "Motomachi-Chūkagai", "元町中華街", "もとまちちゅうかがい", false),
        ("nishi-yokohama", "Nishi-yokohama", "西横浜", "にしよこはま", false),
        ("hoshikawa", "Hoshikawa", "星川", "ほしかわ", false),
        ("futamata-gawa", "Futamata-gawa", "二俣川", "ふたまたがわ", true),
        ("kibogaoka", "Kibōgaoka", "希望ケ丘", "きぼうがおか", false),
        ("seya", "Seya", "瀬谷", "せや", false),
        ("yamato", "Yamato", "大和", "やまと", false),
        ("sagamino", "Sagamino", "相模野", "さがみの", false),
        ("ebina", "Ebina", "海老名", "えびな", true),
        ("center-kita", "Center-Kita", "センター北", "せんたーきた", false),
        ("center-minami", "Center-Minami", "センター南", "せんたーみなみ", false),
        ("kishine-koen", "Kishine-kōen", "岸根公園", "きしねこうえん", false),
        ("mitsuzawa-kamicho", "Mitsuzawa-kamichō", "三ツ沢上町", "みつざわかみちょう", false),
        ("takashimacho", "Takashimachō", "高島町", "たかしまちょう", false),
        ("isezakichojamachi", "Isezakichōjamachi", "伊勢佐木長者町", "いせざきちょうじゃまち", false),
        ("shonandai", "Shōnandai", "湘南台", "しょうなんだい", false),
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
        // Tokyo-area commuter lines (main stations; loops and through services listed end to end).
        .yamanote: ["tokyo", "kanda", "akihabara", "okachimachi", "ueno", "uguisudani", "nippori", "nishi-nippori", "tabata", "komagome", "sugamo", "otsuka", "ikebukuro", "mejiro", "takadanobaba", "shin-okubo", "shinjuku", "yoyogi", "harajuku", "shibuya", "ebisu", "meguro", "gotanda", "osaki", "shinagawa", "takanawa-gateway", "tamachi", "hamamatsucho", "shimbashi", "yurakucho"],
        .keihinTohoku: ["omiya", "saitama-shintoshin", "urawa", "minami-urawa", "kawaguchi", "akabane", "oji", "tabata", "nishi-nippori", "nippori", "uguisudani", "ueno", "okachimachi", "akihabara", "kanda", "tokyo", "yurakucho", "shimbashi", "hamamatsucho", "tamachi", "takanawa-gateway", "shinagawa", "oimachi", "kamata", "kawasaki", "tsurumi", "higashi-kanagawa", "yokohama", "sakuragicho", "kannai", "ishikawacho", "isogo", "hongodai", "ofuna"],
        .saikyo: ["omiya", "musashi-urawa", "akabane", "itabashi", "ikebukuro", "shinjuku", "shibuya", "ebisu", "osaki"],
        .shonanShinjuku: ["omiya", "urawa", "akabane", "ikebukuro", "shinjuku", "shibuya", "ebisu", "osaki", "nishi-oi", "musashi-kosugi", "shin-kawasaki", "yokohama", "totsuka", "ofuna", "fujisawa"],
        .uenoTokyo: ["omiya", "urawa", "akabane", "ueno", "tokyo", "shimbashi", "shinagawa", "kawasaki", "yokohama", "totsuka", "ofuna"],
        .tokaidoLine: ["tokyo", "shimbashi", "shinagawa", "kawasaki", "yokohama", "totsuka", "ofuna", "fujisawa", "chigasaki", "hiratsuka", "odawara", "atami"],
        .yokosuka: ["tokyo", "shimbashi", "shinagawa", "nishi-oi", "musashi-kosugi", "shin-kawasaki", "yokohama", "hodogaya", "higashi-totsuka", "totsuka", "ofuna", "kamakura", "zushi", "yokosuka", "kurihama"],
        .chuoRapid: ["tokyo", "kanda", "ochanomizu", "yotsuya", "shinjuku", "nakano", "koenji", "asagaya", "ogikubo", "nishi-ogikubo", "kichijoji", "mitaka", "musashi-sakai", "kokubunji", "nishi-kokubunji", "tachikawa", "hachioji", "takao"],
        .chuoSobuLocal: ["mitaka", "kichijoji", "nishi-ogikubo", "ogikubo", "asagaya", "koenji", "nakano", "higashi-nakano", "okubo", "shinjuku", "yoyogi", "sendagaya", "shinanomachi", "yotsuya", "ichigaya", "iidabashi", "suidobashi", "ochanomizu", "akihabara", "asakusabashi", "ryogoku", "kinshicho", "kameido", "shin-koiwa", "koiwa", "ichikawa", "motoyawata", "nishi-funabashi", "funabashi", "tsudanuma", "inage", "chiba"],
        .sobuRapid: ["tokyo", "shin-nihombashi", "bakurocho", "kinshicho", "shin-koiwa", "ichikawa", "funabashi", "tsudanuma", "inage", "chiba"],
        .keiyo: ["tokyo", "hatchobori", "shiomi", "shin-kiba", "kasai-rinkai-koen", "maihama", "shin-urayasu", "minami-funabashi", "kaihimmakuhari", "soga"],
        .musashino: ["fuchuhommachi", "nishi-kokubunji", "shin-akitsu", "musashi-urawa", "minami-urawa", "minami-koshigaya", "shin-matsudo", "nishi-funabashi", "minami-funabashi"],
        .nambu: ["kawasaki", "musashi-kosugi", "musashi-mizonokuchi", "noborito", "bubaigawara", "tachikawa"],
        .yokohamaLine: ["yokohama", "higashi-kanagawa", "kikuna", "shin-yokohama", "nagatsuta", "machida", "sagamihara", "hashimoto", "hachioji"],
        .jobanRapid: ["shinagawa", "tokyo", "ueno", "nippori", "kita-senju", "matsudo", "kashiwa", "abiko", "toride"],
        .jobanLocal: ["ayase", "kita-senju", "kanamachi", "matsudo", "kashiwa", "abiko", "toride"],
        .utsunomiya: ["tokyo", "ueno", "akabane", "urawa", "omiya", "kuki", "koga", "oyama", "utsunomiya"],
        .takasaki: ["tokyo", "ueno", "akabane", "urawa", "omiya", "ageo", "okegawa", "konosu", "kumagaya", "honjo", "takasaki"],
        .tokyoMonorail: ["hamamatsucho", "tennozu-isle", "haneda-airport-t3", "haneda-airport-t1-t2"],
        .metroGinza: ["shibuya", "omotesando", "gaiemmae", "aoyama-itchome", "akasaka-mitsuke", "tameike-sanno", "toranomon", "shimbashi", "ginza", "kyobashi", "nihombashi", "mitsukoshimae", "kanda", "suehirocho", "ueno-hirokoji", "ueno", "inaricho", "tawaramachi", "asakusa"],
        .metroMarunouchi: ["ikebukuro", "shin-otsuka", "myogadani", "korakuen", "hongo-sanchome", "ochanomizu", "awajicho", "otemachi", "tokyo", "ginza", "kasumigaseki", "kokkai-gijidomae", "akasaka-mitsuke", "yotsuya", "yotsuya-sanchome", "shinjuku-gyoemmae", "shinjuku-sanchome", "shinjuku", "nishi-shinjuku", "nakano-sakaue", "minami-asagaya", "ogikubo"],
        .metroHibiya: ["naka-meguro", "ebisu", "hiroo", "roppongi", "kamiyacho", "kasumigaseki", "hibiya", "ginza", "higashi-ginza", "tsukiji", "hatchobori", "kayabacho", "ningyocho", "akihabara", "naka-okachimachi", "ueno", "minami-senju", "kita-senju"],
        .metroTozai: ["nakano", "takadanobaba", "waseda", "kagurazaka", "iidabashi", "kudanshita", "takebashi", "otemachi", "nihombashi", "kayabacho", "monzen-nakacho", "kiba", "toyocho", "nishi-kasai", "kasai", "urayasu", "gyotoku", "nishi-funabashi"],
        .metroChiyoda: ["yoyogi-uehara", "yoyogi-koen", "meiji-jingumae", "omotesando", "nogizaka", "akasaka", "kokkai-gijidomae", "kasumigaseki", "hibiya", "nijubashimae", "otemachi", "shin-ochanomizu", "yushima", "nezu", "sendagi", "nishi-nippori", "machiya", "kita-senju", "ayase"],
        .metroYurakucho: ["wakoshi", "kotake-mukaihara", "ikebukuro", "higashi-ikebukuro", "gokokuji", "edogawabashi", "iidabashi", "ichigaya", "kojimachi", "nagatacho", "sakuradamon", "yurakucho", "ginza-itchome", "shintomicho", "tsukishima", "toyosu", "tatsumi", "shin-kiba"],
        .metroHanzomon: ["shibuya", "omotesando", "aoyama-itchome", "nagatacho", "hanzomon", "kudanshita", "jimbocho", "otemachi", "mitsukoshimae", "suitengumae", "kiyosumi-shirakawa", "sumiyoshi", "kinshicho", "oshiage"],
        .metroNamboku: ["meguro", "shirokanedai", "shirokane-takanawa", "azabu-juban", "roppongi-itchome", "tameike-sanno", "nagatacho", "yotsuya", "ichigaya", "iidabashi", "korakuen", "todaimae", "hon-komagome", "komagome", "oji", "akabane-iwabuchi"],
        .metroFukutoshin: ["wakoshi", "kotake-mukaihara", "ikebukuro", "zoshigaya", "nishi-waseda", "higashi-shinjuku", "shinjuku-sanchome", "kita-sando", "meiji-jingumae", "shibuya"],
        .toeiAsakusa: ["nishi-magome", "togoshi", "gotanda", "sengakuji", "mita", "daimon", "shimbashi", "higashi-ginza", "takaracho", "nihombashi", "ningyocho", "higashi-nihombashi", "asakusabashi", "kuramae", "asakusa", "oshiage"],
        .toeiMita: ["meguro", "shirokanedai", "shirokane-takanawa", "mita", "onarimon", "uchisaiwaicho", "hibiya", "otemachi", "jimbocho", "suidobashi", "kasuga", "hakusan", "sugamo", "nishi-sugamo", "shin-itabashi", "takashimadaira", "nishi-takashimadaira"],
        .toeiShinjuku: ["shinjuku", "shinjuku-sanchome", "akebonobashi", "ichigaya", "kudanshita", "jimbocho", "ogawamachi", "iwamotocho", "bakuro-yokoyama", "hamacho", "morishita", "sumiyoshi", "ojima", "funabori", "ichinoe", "mizue", "shinozaki", "motoyawata"],
        .toeiOedo: ["tochomae", "shinjuku-nishiguchi", "higashi-shinjuku", "ushigome-kagurazaka", "iidabashi", "kasuga", "hongo-sanchome", "ueno-okachimachi", "kuramae", "ryogoku", "morishita", "kiyosumi-shirakawa", "monzen-nakacho", "tsukishima", "kachidoki", "shiodome", "daimon", "akabanebashi", "azabu-juban", "roppongi", "aoyama-itchome", "kokuritsu-kyogijo", "yoyogi", "shinjuku", "nakano-sakaue", "nerima", "hikarigaoka"],
        .tokyuToyoko: ["shibuya", "daikanyama", "naka-meguro", "yutenji", "gakugei-daigaku", "toritsu-daigaku", "jiyugaoka", "den-en-chofu", "tamagawa", "musashi-kosugi", "motosumiyoshi", "hiyoshi", "tsunashima", "okurayama", "kikuna", "myorenji", "hakuraku", "tammachi", "yokohama"],
        .tokyuMeguro: ["meguro", "fudomae", "musashi-koyama", "ookayama", "den-en-chofu", "tamagawa", "musashi-kosugi", "motosumiyoshi", "hiyoshi", "shin-tsunashima", "shin-yokohama"],
        .tokyuDenEnToshi: ["shibuya", "ikejiri-ohashi", "sangen-jaya", "komazawa-daigaku", "yoga", "futako-tamagawa", "takatsu", "mizonokuchi", "saginuma", "tama-plaza", "azamino", "aobadai", "nagatsuta", "chuo-rinkan"],
        .keikyuMain: ["sengakuji", "shinagawa", "kitashinagawa", "aomono-yokocho", "heiwajima", "keikyu-kamata", "keikyu-kawasaki", "kanagawa-shimmachi", "yokohama", "hinodecho", "kamiooka", "kanazawa-bunko", "kanazawa-hakkei", "yokosuka-chuo", "horinouchi", "uraga"],
        .minatomirai: ["yokohama", "shin-takashima", "minatomirai", "bashamichi", "nihon-odori", "motomachi-chukagai"],
        .sotetsuMain: ["yokohama", "nishi-yokohama", "hoshikawa", "futamata-gawa", "kibogaoka", "seya", "yamato", "sagamino", "ebina"],
        .yokohamaBlue: ["azamino", "center-kita", "center-minami", "shin-yokohama", "kishine-koen", "mitsuzawa-kamicho", "yokohama", "takashimacho", "sakuragicho", "kannai", "isezakichojamachi", "kamiooka", "totsuka", "shonandai"],
    ]

    /// Stops before the own track where the line's named trains board (through-running).
    private static let throughPrefixes: [ShinkansenLine: [String]] = [
        .yamagata: ["tokyo", "ueno", "omiya"],
        .akita: ["tokyo", "ueno", "omiya", "sendai"],
        .joetsu: ["tokyo", "ueno"],
        .hokuriku: ["tokyo", "ueno", "omiya", "kumagaya", "honjo-waseda"],
    ]

    /// Line order used to sort a station's lines (busiest first).
    /// Shinkansen first, then JR Tokyo-area lines (the big Yokohama–Tokyo trunk lines first),
    /// then subway and private lines.
    static let linePriority: [ShinkansenLine] = {
        let shinkansen: [ShinkansenLine] = [
            .tokaido, .tohoku, .sanyo, .hokuriku, .joetsu, .kyushu, .yamagata, .akita, .hokkaido, .nishiKyushu,
        ]
        let jr: [ShinkansenLine] = [
            .tokaidoLine, .keihinTohoku, .yamanote, .yokosuka, .uenoTokyo, .shonanShinjuku, .chuoRapid,
            .chuoSobuLocal, .saikyo, .sobuRapid, .utsunomiya, .takasaki, .jobanRapid, .jobanLocal, .keiyo,
            .nambu, .yokohamaLine, .musashino, .tokyoMonorail,
        ]
        return shinkansen + jr + LineCategory.subway.lines + LineCategory.privateRail.lines
    }()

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
            // One fuzzy hit, or a big station whose other fuzzy hits are small ones that only
            // share its name as a prefix ("Kanazwa" → Kanazawa, not Kanazawa-bunko).
            let onlyMajor = top.isMajor && fuzzy.dropFirst().allSatisfy { !$0.isMajor }
            return fuzzy.count == 1 || onlyMajor ? top : nil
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
            // Kana and kanji, plus the iteration mark 々 (U+3005) as in 代々木.
            text.unicodeScalars.filter { $0.value >= 0x3040 || $0.value == 0x3005 }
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
