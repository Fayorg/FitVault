import AppKit
import SwiftUI

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255,
                green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }

    static let metricSleep = Color(light: 0x4B49C8, dark: 0xA5A3FF)
    static let metricHeart = Color(light: 0xD92D20, dark: 0xFF7A70)
    static let metricWeight = Color(light: 0x0B7285, dark: 0x6FD3E3)
    static let metricFood = Color(light: 0xA84C00, dark: 0xFFB454)
    static let metricHRV = Color(light: 0x8A3AB9, dark: 0xDD9BFF)
    static let statusGood = Color(light: 0x1A7A37, dark: 0x5DDB7C)
    static let statusWarning = Color(light: 0xA84C00, dark: 0xFFB454)
}
