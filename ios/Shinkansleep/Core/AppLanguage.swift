//
//  AppLanguage.swift
//  Shinkansleep — Core
//
//  Which language the app is showing right now. String Catalog lookups follow
//  `Bundle.main.preferredLocalizations` (the app ships en + ja), so text built in code
//  (line names, templates) follows the same choice and never mixes languages on one screen.
//
//  Pure Foundation: compiled on Linux (where it answers English).
//

import Foundation

enum AppLanguage {
    /// True when the app's strings resolve to Japanese.
    static var isJapanese: Bool {
        // Wave 3 (visitor): visitor mode with "English first" keeps code-built text in English.
        if VisitorMode.forcesEnglish() { return false }
        return isJapanese(Bundle.main.preferredLocalizations.first)
    }

    /// `key` looked up in the app's String Catalog (the key itself when there is no entry).
    /// For text that reaches the UI as a `String` (labels from Core enums).
    static func localized(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

    /// "ja", "ja-JP", "ja_JP" → true.
    static func isJapanese(_ identifier: String?) -> Bool {
        identifier?.lowercased().hasPrefix("ja") ?? false
    }
}

extension ShinkansenLine {
    /// Short name in the app's language: "東北" / "Tōhoku", "山手線" / "Yamanote".
    var localizedName: String { localizedName(japanese: AppLanguage.isJapanese) }

    /// Name for sentences in the app's language: "東北新幹線" / "Tōhoku Shinkansen".
    var localizedFullName: String { localizedFullName(japanese: AppLanguage.isJapanese) }

    func localizedName(japanese: Bool) -> String { japanese ? japaneseName : englishName }

    func localizedFullName(japanese: Bool) -> String { japanese ? japaneseFullName : fullName }
}
