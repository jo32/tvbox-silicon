import Foundation
import Testing
@testable import TVCore

@Test func overlappingMusicChannelFailuresCannotShortenActiveCooldown() async {
    let health = MusicHealth(file: nil)
    let now = Date(timeIntervalSince1970: 1_000)
    let key = MusicHealth.key("fixture", .qq, .resolve)
    let other = MusicHealth.key("fixture", .qq, .search)
    let deadline = now.addingTimeInterval(1_200)

    await health.record(key, error: .rateLimited(until: deadline), now: now)
    await health.record(key, error: .timeout, now: now.addingTimeInterval(1))
    #expect(await health.coolingUntil(key, now: now.addingTimeInterval(121)) == deadline)
    await health.record(key, error: .rateLimited(until: now.addingTimeInterval(300)), now: now.addingTimeInterval(2))
    #expect(await health.coolingUntil(key, now: now.addingTimeInterval(301)) == deadline)
    #expect(await health.coolingUntil(other, now: now) == nil)

    let later = now.addingTimeInterval(1_800)
    await health.record(key, error: .rateLimited(until: later), now: now.addingTimeInterval(3))
    #expect(await health.coolingUntil(key, now: deadline) == later)
    #expect(await health.coolingUntil(key, now: later) == nil)

    // A successful response still clears the backoff.
    await health.record(key, error: nil, now: now.addingTimeInterval(4))
    #expect(await health.coolingUntil(key, now: now.addingTimeInterval(4)) == nil)
}
