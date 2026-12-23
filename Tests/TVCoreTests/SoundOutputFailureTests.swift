import Foundation
import Testing
@testable import TVCore

// #8946: a Mac whose sound output fails stops every song at once; that is not the source's failure.
@Test func aSoundOutputErrorIsFoundUnderThePlayersOwn() {
    let hardware = NSError(domain: "CoreMediaErrorDomain", code: 2_003_329_396)
    let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSUnderlyingErrorKey: hardware])
    #expect(SoundOutputFailure.isBehind(hardware) && SoundOutputFailure.isBehind(wrapped))
    #expect(SoundOutputFailure.summary(wrapped) == "-11800 > 2003329396")
    let network = NSError(domain: "AVFoundationErrorDomain", code: -11800,
                          userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: -1005)])
    #expect(!SoundOutputFailure.isBehind(network) && !SoundOutputFailure.isBehind(nil))
    #expect(SoundOutputFailure.summary(nil) == "-")
}
