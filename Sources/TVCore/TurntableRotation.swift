import Foundation

/// Visual rotation of the vinyl platter only; never a change to the audio playback rate.
public enum TurntableRotation: String, CaseIterable, Sendable {
    case standard, gentle, slow

    public static let key = "music.turntable.rotation"

    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .standard
    }

    public var rpm: Float {
        switch self {
        case .standard: 100.0 / 3.0
        case .gentle: 22
        case .slow: 16
        }
    }

    /// Clockwise when viewed from above, in radians per second.
    public var radiansPerSecond: Float { -2 * .pi * rpm / 60 }

    public var label: String {
        switch self {
        case .standard: L10n.text("Standard (33⅓ RPM)")
        case .gentle: L10n.text("Gentle (22 RPM)")
        case .slow: L10n.text("Slow (16 RPM)")
        }
    }
}
