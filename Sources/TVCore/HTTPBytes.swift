import Foundation
import os

/// A response body to read as it arrives, as `URLSession.bytes(for:)` gives it, that lets its request go when nobody
/// reads it. A request whose `AsyncBytes` is cancelled or dropped before anything iterates it stays in its session's
/// outstanding tasks for the rest of the run, with its request, response, error and connection objects: measured on
/// macOS 27.3, 200 of 200 were kept, cancelled or not, while any iteration, even of one byte, let them go. Every
/// "headers only" check (a file's size, a channel's response time, a relay's redirect) and every early return on a
/// refused status left one behind; a Mac with a live room left open held 109,000 of them, 1.8 GB, after 39 hours.
/// A body nobody iterated is cancelled and iterated once when this is let go.
public final class HTTPBytes: AsyncSequence, @unchecked Sendable {
    public typealias Element = UInt8
    public typealias AsyncIterator = URLSession.AsyncBytes.AsyncIterator

    private let bytes: URLSession.AsyncBytes
    private let started = OSAllocatedUnfairLock(initialState: false)

    init(_ bytes: URLSession.AsyncBytes) { self.bytes = bytes }

    /// The request, to cancel it.
    public var task: URLSessionDataTask { bytes.task }

    public func makeAsyncIterator() -> AsyncIterator {
        started.withLock { $0 = true }
        return bytes.makeAsyncIterator()
    }

    deinit {
        guard !started.withLock({ $0 }) else { return }
        nonisolated(unsafe) let bytes = bytes
        bytes.task.cancel()
        Task.detached {
            var iterator = bytes.makeAsyncIterator()
            _ = try? await iterator.next()
        }
    }
}

extension URLSession {
    /// `bytes(for:delegate:)`, whose request is let go when its body isn't read (`HTTPBytes`). Use this, never
    /// `bytes(for:)`: `HTTPBytesTests` fails on a call to it.
    public func httpBytes(for request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (HTTPBytes, URLResponse) {
        let (bytes, response) = try await bytes(for: request, delegate: delegate)
        return (HTTPBytes(bytes), response)
    }
}
