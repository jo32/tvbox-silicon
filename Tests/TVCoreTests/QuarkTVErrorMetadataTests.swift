import Foundation
import Testing
@testable import TVCore

/// Only error metadata is tested here, without an account, token exchange,
/// service request, or a download link.
@Test func quarkTVErrorMetadataPreservesExplicitFailureOverTransportStatus() throws {
    let success: [String: Any] = ["errno": NSNumber(value: 0), "status": NSNumber(value: 200)]
    #expect(QuarkTV.failure(success, status: 204) == nil)

    // Some interfaces return HTTP 200 for an application-level error.
    let appError: [String: Any] = [
        "errno": NSNumber(value: 42), "status": NSNumber(value: 400), "error_info": "Fixture error"
    ]
    let explicit = try #require(QuarkTV.failure(appError, status: 200))
    #expect(explicit.errno == 42)
    #expect(explicit.message == "Fixture error")

    let serviceError = try #require(QuarkTV.failure(["status": NSNumber(value: -1)], status: 200))
    #expect(serviceError.errno == -1)
    #expect(serviceError.message == "")

    let transportError = try #require(QuarkTV.failure([:], status: 503))
    #expect(transportError.errno == 503)
    #expect(transportError.message == "")
}

/// A transport error may contain a full address in its userInfo. Diagnostics
/// must still report only its error code, not the request's address.
@Test func quarkTVTransportErrorDescriptionOmitsAddress() {
    let address = "https://example.invalid/path?marker=synthetic-private-metadata"
    let failure = URLError(.timedOut, userInfo: [
        NSURLErrorFailingURLStringErrorKey: address,
        NSLocalizedDescriptionKey: "Synthetic request failed: " + address
    ])
    let description = QuarkTV.describe(failure)
    #expect(description == "URLError \(URLError.Code.timedOut.rawValue)")
    #expect(!description.contains(address))
    #expect(!description.contains("synthetic-private-metadata"))
}
