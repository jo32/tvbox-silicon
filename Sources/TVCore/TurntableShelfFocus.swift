import Foundation

/// The record in front of the Turntable shelf. Observation notifies on every write, even when the index is
/// unchanged, so a progress sync that writes the same record again redrew the Record Player menu (#9794).
public enum TurntableShelfFocus {
    /// The index to publish, or nil when the shelf is still on the same record.
    public static func published(current: Int, next: Int) -> Int? {
        current == next ? nil : next
    }
}
