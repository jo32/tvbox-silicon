import Testing
@testable import TVCore

@Test func mangaScrubberThumbSharesTheViewportButStaysGrabbable() {
    #expect(MangaScrubberGeometry.thumbHeight(viewport: 800, content: 8000) == 80)
    #expect(MangaScrubberGeometry.thumbHeight(viewport: 800, content: 40_000) == MangaScrubberGeometry.minimumThumb)
    #expect(MangaScrubberGeometry.thumbHeight(viewport: 800, content: 800) == MangaScrubberGeometry.minimumThumb)
    #expect(MangaScrubberGeometry.thumbHeight(viewport: 0, content: 800) == MangaScrubberGeometry.minimumThumb)
}

@Test func mangaScrubberMapsDragToAFractionWithinTheTrack() {
    let thumb = MangaScrubberGeometry.thumbHeight(viewport: 800, content: 8000) // 80
    let track = 800.0
    #expect(MangaScrubberGeometry.fraction(dragY: thumb / 2, thumbHeight: thumb, trackHeight: track) == 0)
    #expect(MangaScrubberGeometry.fraction(dragY: 800 - thumb / 2, thumbHeight: thumb, trackHeight: track) == 1)
    #expect(MangaScrubberGeometry.fraction(dragY: 400, thumbHeight: thumb, trackHeight: track) == 0.5)
    #expect(MangaScrubberGeometry.fraction(dragY: -100, thumbHeight: thumb, trackHeight: track) == 0)
    #expect(MangaScrubberGeometry.fraction(dragY: 1000, thumbHeight: thumb, trackHeight: track) == 1)
    #expect(MangaScrubberGeometry.fraction(dragY: 400, thumbHeight: thumb, trackHeight: thumb) == 0)
}

@Test func mangaScrubberProgressAndOffsetRoundTrip() {
    let content = 8000.0, viewport = 800.0
    for fraction in [0.0, 0.1, 0.45, 0.99, 1.0] {
        let offset = MangaScrubberGeometry.offset(fraction: fraction, content: content, viewport: viewport)
        #expect(MangaScrubberGeometry.progress(offset: offset, content: content, viewport: viewport) == fraction)
    }
    #expect(MangaScrubberGeometry.progress(offset: 0, content: viewport, viewport: viewport) == 0)
    #expect(MangaScrubberGeometry.offset(fraction: 2, content: content, viewport: viewport) == 7200)
    #expect(MangaScrubberGeometry.offset(fraction: -1, content: content, viewport: viewport) == 0)
}
