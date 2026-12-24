import Foundation
import Testing
@testable import TVCore

struct MachineFormatTests {
    /// HLS, DASH and mpv require a period as the decimal separator even when the device's region uses a comma.
    @Test func machineReadableNumbersAlwaysUseADot() {
        #expect(String(format: "%.3f", locale: Locale(identifier: "de_DE"), 0.333) == "0,333")
        #expect(MachineFormat.string("#EXTINF:%.3f,", 0.333) == "#EXTINF:0.333,")
        #expect(MachineFormat.string("#EXTINF:%.6f,", 6.0) == "#EXTINF:6.000000,")
        #expect(MachineFormat.string("FRAME-RATE=%.3f", 29.97) == "FRAME-RATE=29.970")
    }

    @Test func mpvSubtitlePropertiesAreParseableNumbers() throws {
        let properties = Dictionary(uniqueKeysWithValues: SubtitleStyle().mpvProperties)
        for key in ["sub-font-size", "sub-outline-size", "sub-shadow-offset", "sub-pos"] {
            let value = try #require(properties[key])
            #expect(!value.contains(","))
            #expect(Double(value) != nil)
        }
        for key in ["sub-color", "sub-outline-color", "sub-shadow-color", "sub-back-color"] {
            let parts = try #require(properties[key]).split(separator: "/")
            #expect(parts.count == 4)
            #expect(parts.allSatisfy { Double($0) != nil })
        }
    }
}
