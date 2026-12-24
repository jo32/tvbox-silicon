import Foundation
import Testing
@testable import TVCore

/// A minimal SMB_FIND_FILE_BOTH_DIRECTORY_INFO record with a synthetic name.
private func directoryRecord(_ name: String, next: UInt32) -> Data {
    let utf16 = Data(name.utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] })
    var entry = SMB1Writer()
    entry.u32(next); entry.u32(0); entry.u64(0); entry.u64(0)
    entry.u64(0); entry.u64(0); entry.u64(42); entry.u64(42); entry.u32(0x20)
    entry.u32(UInt32(utf16.count)); entry.u32(0); entry.u8(0); entry.u8(0)
    entry.append(Data(count: 24)); entry.append(utf16)
    return entry.data
}

@Test func smb1DirectoryNextOffsetCannotOverlapItsOwnRecord() {
    // The malformed offset points four bytes into the first record. There is enough data
    // to decode the overlapping fixed header and its fabricated empty name as a second entry.
    let malformed = directoryRecord("ok", next: 4)
    let entries = SMB1Client.entries(malformed, count: 2)
    #expect(entries.map(\.name) == ["ok"])
    #expect(entries.first?.size == 42)

    // A real next record may follow immediately or after padding.
    for padding in [0, 2] {
        let first = directoryRecord("ok", next: UInt32(98 + padding)) + Data(count: padding)
        let second = directoryRecord("next", next: 0)
        #expect(SMB1Client.entries(first + second, count: 2).map(\.name) == ["ok", "next"])
    }
}
