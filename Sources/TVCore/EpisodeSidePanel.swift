/// A full-screen player's measured picture area, not the device orientation or size class:
/// a landscape iPad in a narrow Split View may still need the existing sheet.
public enum EpisodeSidePanel {
    public static func offered(width: Double, height: Double, inline: Bool) -> Bool {
        !inline && width.isFinite && height.isFinite && width > height && width >= 600 && height >= 280
    }

    /// Keep most of the picture visible even on a phone.
    public static func width(for area: Double) -> Double {
        guard area.isFinite, area > 0 else { return 0 }
        return min(360, area * 0.45)
    }
}
