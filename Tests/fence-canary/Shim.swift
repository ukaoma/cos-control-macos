import SwiftUI

// Canary-only. COSPalette lives in Views.swift, which drags in the whole app;
// the canary compiles the REAL Sources/COSConfirm.swift and Sources/COSBrand.swift
// and stubs only the palette. The component under test is the shipped one, not a
// copy of it -- a canary that re-implements its subject proves nothing.
enum COSPalette {
    static let ink = Color(red: 0.12, green: 0.09, blue: 0.07)
    static let card = Color(nsColor: .controlBackgroundColor)
    static let line = Color(nsColor: .separatorColor)
    static let amber = Color(red: 0.79, green: 0.50, blue: 0.27)
    static let gold = Color(red: 0.79, green: 0.66, blue: 0.43)
    static let cream = Color(red: 0.96, green: 0.94, blue: 0.90)
    static let panel = Color(nsColor: .windowBackgroundColor)
    static let green = Color(red: 0.20, green: 0.58, blue: 0.34)
    static let accent = Color.accentColor
    static let danger = Color.red
    static let muted = Color.secondary
    static let raised = Color(nsColor: .controlBackgroundColor)
    // 0.5.402: words on a gold fill, and the pet's fixed gold, as COSBrand uses them.
    static let onGold = Color(red: 0.12, green: 0.09, blue: 0.07)
    static let espressoGold = Color(red: 0.79, green: 0.66, blue: 0.43)
}

// 0.5.402: the look's name and key, which cosControlTheme's look-keyed identity reads (COSLook lives in Views.swift).
enum COSLook: String {
    case amber, espresso
    static let defaultsKey = "cos.look"
    static let appliedKey = "cos.look.applied"
    static var current: COSLook { .amber }
    static func parse(_ raw: String?) -> COSLook { raw == COSLook.espresso.rawValue ? .espresso : .amber }
}
