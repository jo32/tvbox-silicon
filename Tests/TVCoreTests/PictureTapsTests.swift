import Foundation
import Testing
@testable import TVCore
@Test func aspectRatiosAreRememberedPerOrientationFromTheOldSingleChoice() throws {
    let suite = "picture-aspect-orientation." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // Nothing picked yet: on by default, Original for both shapes.
    #expect(!PictureAspect.byOrientation(defaults))
    #expect(PictureAspect.remembered(for: .landscape, defaults: defaults) == .original)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .original)
    // The old single choice is where both shapes start (the migration).
    defaults.set(PictureAspect.standard.rawValue, forKey: PictureAspect.key)
    #expect(PictureAspect.remembered(for: .landscape, defaults: defaults) == .standard)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .standard)
    // Picking for portrait leaves landscape at the old choice, and the shared value follows the last pick.
    PictureAspect.remember(.widescreen, for: .portrait, defaults: defaults)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .widescreen)
    #expect(PictureAspect.remembered(for: .landscape, defaults: defaults) == .standard)
    #expect(defaults.string(forKey: PictureAspect.key) == PictureAspect.widescreen.rawValue)
    // A later landscape pick doesn't move portrait.
    PictureAspect.remember(.eighteenNine, for: .landscape, defaults: defaults)
    #expect(PictureAspect.remembered(for: .landscape, defaults: defaults) == .eighteenNine)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .widescreen)
    // Turned off, and a damaged bucket value falls back to the shared choice.
    defaults.set(false, forKey: PictureAspect.byOrientationKey)
    #expect(!PictureAspect.byOrientation(defaults))
    defaults.set("nowhere", forKey: PictureOrientation.portrait.key)
    #expect(PictureAspect.remembered(for: .portrait, defaults: defaults) == .eighteenNine)
}
@Test func theFirstKnownSizeLocksTheOrientationBucket() {
    var lock = AspectOrientationLock()
    // No size yet, or only one side of it: nothing locks.
    #expect(lock.sizeArrived(.zero) == nil)
    #expect(lock.sizeArrived(CGSize(width: 1080, height: 0)) == nil)
    #expect(lock.orientation == nil)
    // The first whole size decides, and a later size of the other shape can't flip it.
    #expect(lock.sizeArrived(CGSize(width: 1080, height: 1920)) == .apply(.portrait))
    #expect(lock.sizeArrived(CGSize(width: 1920, height: 1080)) == nil)
    #expect(lock.orientation == .portrait)
    // The next video decides afresh; square counts as landscape.
    lock.reset()
    #expect(lock.sizeArrived(CGSize(width: 720, height: 720)) == .apply(.landscape))
}
@Test func aHandPickedRatioIsNotReplacedWhenTheSizeArrives() {
    var lock = AspectOrientationLock()
    lock.pickedByHand(.standard)
    // The pick is remembered for the bucket the size locks, not overwritten by it.
    #expect(lock.sizeArrived(CGSize(width: 1920, height: 1080)) == .remember(.landscape, .standard))
    // A title's own remembered picture suppresses the bucket entirely.
    var titled = AspectOrientationLock()
    titled.suppress()
    #expect(titled.sizeArrived(CGSize(width: 1080, height: 1920)) == nil)
    #expect(titled.orientation == .portrait)
}

@Test func leftEdgeBackSafeZoneSeparatesBackFromSeek() {
    #expect(PictureEdgeBack.begins(fromX: 12, velocityX: 120))
    #expect(!PictureEdgeBack.begins(fromX: 12, velocityX: -120))
    #expect(!PictureEdgeBack.begins(fromX: 40, velocityX: 120))
    // Landscape Dynamic Island / notch widens the leading safe area.
    #expect(PictureEdgeBack.begins(fromX: 60, velocityX: 120, safeLeading: 59))
    #expect(!PictureEdgeBack.begins(fromX: 80, velocityX: 120, safeLeading: 59))
    #expect(PictureEdgeBack.triggers(translationX: 64, velocityX: 50))
    #expect(PictureEdgeBack.triggers(translationX: 25, velocityX: 600))
    #expect(!PictureEdgeBack.triggers(translationX: 30, velocityX: 100))
}
