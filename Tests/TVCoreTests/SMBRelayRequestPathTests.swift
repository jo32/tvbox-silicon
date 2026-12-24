import Testing
@testable import TVCore

@Test func smbRelayDoesNotInterpretAnEmptyPathOrAQueryAsAFileRoute() {
    // Synthetic request targets only: no listener, SMB share or account.
    let token = "test-token"
    for target in ["?", "??", "?/test-token/7", "/?x=1", "/test-token", "/wrong/7", "/test-token/no"] {
        #expect(SMBRelay.fileNumber(in: target[...], token: token) == nil)
    }
    #expect(SMBRelay.fileNumber(in: "/test-token/7/file.bin"[...], token: token) == 7)
    #expect(SMBRelay.fileNumber(in: "/test-token/7/file.bin?x=1"[...], token: token) == 7)
}
