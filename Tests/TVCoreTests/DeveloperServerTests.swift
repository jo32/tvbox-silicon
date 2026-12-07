import XCTest
@testable import TVCore

final class DeveloperServerTests: XCTestCase {
    func testOnlyLocalServersCount() {
        for local in ["http://192.168.1.20:8686/tvbox.json", "http://10.0.0.2/x", "http://172.20.1.1/x", "http://127.0.0.1:8686/a",
                      "http://localhost:8686/a", "http://mac-mini.local:8686/a", "http://[fd00::1]:8686/a"] {
            XCTAssertTrue(DeveloperServer.isLocal(URL(string: local)!), local)
        }
        for remote in ["https://example.com/tvbox.json", "http://8.8.8.8/x", "http://172.32.0.1/x", "http://192.169.1.1/x",
                       "http://10.example.com/x", "file:///tmp/tvbox.json"] {
            XCTAssertFalse(DeveloperServer.isLocal(URL(string: remote)!), remote)
        }
    }

    func testMarkerNeedsTokenAndLocalOrigin() throws {
        let body = #"{"yingxiaDev":{"token":"0123456789abcdef","revision":3},"sites":[{"key":"a","name":"a","type":3,"api":"./a.js"}]}"#
        let local = try Subscription.parse(Data(body.utf8), origin: URL(string: "http://192.168.1.20:8686/tvbox.json")!)
        XCTAssertEqual(DeveloperServer.marker(local)?.token, "0123456789abcdef")
        XCTAssertEqual(DeveloperServer.marker(local)?.revision, 3)
        let remote = try Subscription.parse(Data(body.utf8), origin: URL(string: "https://example.com/tvbox.json")!)
        XCTAssertNil(DeveloperServer.marker(remote))
        let plain = try Subscription.parse(Data(#"{"sites":[{"key":"a","name":"a","type":3,"api":"./a.js"}]}"#.utf8), origin: URL(string: "http://192.168.1.20:8686/tvbox.json")!)
        XCTAssertNil(DeveloperServer.marker(plain))
    }

    func testWatcherSleepsAfterTenFailures() {
        XCTAssertEqual(DeveloperServer.retryDelay(afterFailures: 1), 2)
        XCTAssertEqual(DeveloperServer.retryDelay(afterFailures: 9), 18)
        XCTAssertNil(DeveloperServer.retryDelay(afterFailures: 10))
    }

    func testMethodsAndSummaries() {
        XCTAssertEqual(DeveloperServer.method(["filter": "true"]), "home")
        XCTAssertEqual(DeveloperServer.method(["t": "1", "pg": "2"]), "category 1 page 2")
        XCTAssertEqual(DeveloperServer.method(["ids": "42"]), "detail 42")
        XCTAssertEqual(DeveloperServer.method(["wd": "爱"]), "search 爱")
        XCTAssertEqual(DeveloperServer.method(["play": "x", "flag": "A"]), "play x")
        XCTAssertEqual(DeveloperServer.summary(["class": .array([.string("a")]), "list": .array([])]), "1 categories · 0 items")
        XCTAssertEqual(DeveloperServer.summary(["parse": .number(0), "url": .string("https://v/a.m3u8")]), "parse=0 https://v/a.m3u8")
    }
}
