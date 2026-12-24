import Foundation
import Testing
@testable import TVCore

@Test func pluginArchiveEndSignatureNeedsItsCompleteFixedRecord() {
    let signature = Data([0x50, 0x4B, 0x05, 0x06])
    let prefix = Data("synthetic metadata".utf8)
    let complete = prefix + signature + Data(count: 18)
    #expect(PluginDownloads.isArchive(complete))
    for trailing in 0..<18 {
        let truncated = prefix + signature + Data(count: trailing)
        #expect(!PluginDownloads.isArchive(truncated))
        #expect(PluginDownloads.spoils(complete, with: truncated))
    }
    #expect(!PluginDownloads.isArchive(Data()))
}

@Test func pluginArchiveCanStillFindAnEarlierEndRecordAndBareDex() {
    let signature = Data([0x50, 0x4B, 0x05, 0x06])
    // Use a synthetic fixed-record stub; this check is not a full ZIP validator.
    let complete = signature + Data(count: 18)
    #expect(PluginDownloads.isArchive(complete))
    #expect(PluginDownloads.isArchive(complete + Data(count: 65_535)))
    // An end-signature-shaped string in a comment does not shadow the earlier complete record.
    #expect(PluginDownloads.isArchive(complete + signature))
    #expect(PluginDownloads.isArchive(Data("dex\n035".utf8)))
}
