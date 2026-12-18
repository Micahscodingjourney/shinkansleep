//
//  VisitorLocale.swift
//  Shinkansleep — Features/Visitor
//
//  Wave 3 (visitor): "English first". With visitor mode on, SwiftUI text resolves in English
//  (the environment locale drives String Catalog lookups) and code-built text follows through
//  `AppLanguage.isJapanese` (which reads the same setting). Clocks still use the device's
//  region settings for 12/24-hour time.
//

import SwiftUI

private struct VisitorLocaleModifier: ViewModifier {
    @State private var visitor = VisitorStore.shared

    @ViewBuilder
    func body(content: Content) -> some View {
        if visitor.settings.forcesEnglish {
            content.environment(\.locale, Self.englishLocale)
        } else {
            content
        }
    }

    /// English, keeping the device's region (so dates and numbers still look familiar).
    private static var englishLocale: Locale {
        let region = Locale.current.region?.identifier ?? "US"
        return Locale(identifier: "en_\(region)")
    }
}

extension View {
    /// Applies visitor mode's English-first locale (no-op when visitor mode is off).
    func visitorLocale() -> some View { modifier(VisitorLocaleModifier()) }
}
