import Foundation
import Testing
@testable import Shinkansleep

@Suite("Board debug (temporary)")
struct BoardDebugTests {
    @Test func printVariants() {
        for text in ["Track 7", "9:12 Track 7", "Takao Track 7", "Local 9:12 Track 7", "Special Rapid 9:12 Track 7",
                     "Special Rapid 9:12 Takao Track 7", "Special Rapid 9:12 Takao Track 7 Cancelled", "9:12 Platform 7", "9:12 7番線"] {
            let row = BoardTextParser.parse(text: [text]).rows.first
            print("BOARDDEBUG [\(text)] platform=\(String(describing: row?.platform)) conf=\(row?.confidence(for: .platform) ?? -1) text=\(row?.text ?? "")")
        }
    }
}
