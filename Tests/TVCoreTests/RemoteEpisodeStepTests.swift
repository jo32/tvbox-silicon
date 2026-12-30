import Testing
@testable import TVCore

struct RemoteEpisodeStepTests {
    @Test func offeredOnlyWhenOnAndThePictureShows() {
        #expect(RemoteEpisodeStep.offered(enabled: true, live: false, showsPicture: true, failed: false))
        #expect(!RemoteEpisodeStep.offered(enabled: false, live: false, showsPicture: true, failed: false))
        #expect(!RemoteEpisodeStep.offered(enabled: true, live: true, showsPicture: true, failed: false))
        #expect(!RemoteEpisodeStep.offered(enabled: true, live: false, showsPicture: false, failed: false))
        #expect(!RemoteEpisodeStep.offered(enabled: true, live: false, showsPicture: true, failed: true))
    }

    @Test func leavesTheClickAtTheEndsAndWhileOpening() {
        #expect(RemoteEpisodeStep.takes(hasStep: true, busy: false))
        #expect(!RemoteEpisodeStep.takes(hasStep: false, busy: false))
        #expect(!RemoteEpisodeStep.takes(hasStep: true, busy: true))
    }
}
