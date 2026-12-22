import CryptoKit
import Foundation
import Testing
@testable import TVCore

private func b64url(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

private func order(_ key: Curve25519.Signing.PrivateKey, _ action: String, exp: Double, tag: String, arg: String = "") -> String {
    let message = Data("g1|\(action)|\(Int(exp))|\(tag)|\(arg)".utf8)
    let signature = try! key.signature(for: message)
    return "\(b64url(message)).\(b64url(signature))"
}

@Test func edgeOrderIsObeyedOnlyWhenSignedUnexpiredAndForThisClient() {
    let key = Curve25519.Signing.PrivateKey(), pub = key.publicKey
    let now = Date(timeIntervalSince1970: 1_800_000_000), soon = (now.timeIntervalSince1970 + 600) * 1000
    let read = { (o: String, tag: String) in EdgeTime.read(order: o, note: "Unofficial copy", key: pub, tag: tag, now: now) }

    #expect(read(order(key, "block", exp: soon, tag: "tag1"), "tag1") == .notice("Unofficial copy"))
    #expect(read(order(key, "freeze", exp: soon, tag: "tag1", arg: "40"), "tag1") == .stutter(40))
    #expect(read(order(key, "freeze", exp: soon, tag: "tag1"), "tag1") == .stutter(25)) // default
    #expect(read(order(key, "quit", exp: soon, tag: "tag1"), "tag1") == .stop)

    // An order for another client kind is ignored.
    #expect(read(order(key, "quit", exp: soon, tag: "other"), "tag1") == .clear)
    // An expired order is ignored.
    #expect(read(order(key, "quit", exp: (now.timeIntervalSince1970 - 1) * 1000, tag: "tag1"), "tag1") == .clear)
    // An unknown action does nothing.
    #expect(read(order(key, "wipe", exp: soon, tag: "tag1"), "tag1") == .clear)
}

@Test func edgeOrderFromAnotherKeyIsRejected() {
    let ours = Curve25519.Signing.PrivateKey(), theirs = Curve25519.Signing.PrivateKey()
    let now = Date(timeIntervalSince1970: 1_800_000_000), soon = (now.timeIntervalSince1970 + 600) * 1000
    let forged = order(theirs, "quit", exp: soon, tag: "tag1")
    #expect(EdgeTime.read(order: forged, note: "", key: ours.publicKey, tag: "tag1", now: now) == .clear)
    // Garbage is safe too.
    #expect(EdgeTime.read(order: "nonsense", note: "", key: ours.publicKey, tag: "tag1", now: now) == .clear)
    #expect(EdgeTime.read(order: "a.b", note: "", key: ours.publicKey, tag: "tag1", now: now) == .clear)
}

@Test func edgeTagIsEightBytesOfHexAndKeyLoads() {
    #expect(EdgeTime.tag.count == 16 && EdgeTime.tag.allSatisfy { $0.isHexDigit })
    #expect(EdgeTime.trustKey != nil)
    #expect(!EdgeTime.endpoint.isEmpty && EdgeTime.fieldTime == "t" && EdgeTime.fieldOrder == "n" && EdgeTime.fieldNote == "m")
}
