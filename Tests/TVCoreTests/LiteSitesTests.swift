import Foundation
import Testing
@testable import TVCore

struct LiteSitesTests {
    func site(_ api: String, ext: JSONValue? = nil, type: Int = 3) -> Site {
        Site(key: api, name: api, type: type, api: api, raw: ext.map { ["ext": $0] } ?? [:])
    }

    let ports = ["Jianpian": URL(string: "https://sources.example/v1/js/port-jianpian.js")!]

    @Test func portedClassesStayJarSourcesWithAPortFirst() throws {
        #expect(site("csp_Jianpian").liteScript(in: ports)?.absoluteString == "https://sources.example/v1/js/port-jianpian.js")
        #expect(site("csp_Jianpian").runtime == .jar)
        #expect(site("csp_NoSuchPort").liteScript(in: ports) == nil)
        #expect(site("csp_Jianpian", type: 1).liteScript(in: ports) == nil)
        #expect(site("csp_Jianpian").liteScript(in: [:]) == nil)
    }

    @Test func scriptExtKeepsTheJar() {
        // drpy-style loaders hand the spider a script; the port cannot run it.
        #expect(site("csp_Jianpian", ext: .string("./js/site.js")).liteScript(in: ports) == nil)
        #expect(site("csp_Jianpian", ext: .string("https://host/a.py?x=1")).liteScript(in: ports) == nil)
        #expect(site("csp_Jianpian", ext: .string("https://host/filters.json")).liteScript(in: ports) != nil)
        #expect(site("csp_Jianpian", ext: .object(["filter": .string("a.js")])).liteScript(in: ports) != nil)
    }

    @Test func portsComeFromTheSubscription() throws {
        let document = try Subscription.parse(Data(#"{"yingxia":{"version":1},"sites":[{"key":"a","name":"a","type":3,"api":"csp_A"}],"yingxiaPorts":{"A":"https://s.example/v1/js/port-a.1.js","B":"/v1/js/port-b.js","C":"file:///etc/x.js","D":{}}}"#.utf8), origin: URL(string: "https://s.example/v1/tvbox.json")!)
        let ports = CloudSources.ports(in: document)
        #expect(ports["A"]?.absoluteString == "https://s.example/v1/js/port-a.1.js")
        #expect(ports["B"]?.absoluteString == "https://s.example/v1/js/port-b.js")
        #expect(ports["C"] == nil, "\(String(describing: ports["C"]))")
        #expect(ports["D"] == nil, "\(String(describing: ports["D"]))")
    }

    @Test func emptyAnswersFallBackExceptSearchAndLaterPages() {
        let empty: [String: JSONValue] = ["list": .array([])]
        let item: [String: JSONValue] = ["list": .array([.object(["vod_id": .string("1")])])]
        #expect(LiteSites.unusable(empty, params: [:]) != nil)
        #expect(LiteSites.unusable(["class": .array([.object(["type_id": .string("1")])])], params: [:]) == nil)
        #expect(LiteSites.unusable(empty, params: ["t": "1", "pg": "1"]) != nil)
        #expect(LiteSites.unusable(empty, params: ["t": "1", "pg": "2"]) == nil)
        #expect(LiteSites.unusable(item, params: ["t": "1", "pg": "1"]) == nil)
        #expect(LiteSites.unusable(empty, params: ["wd": "x", "pg": "1"]) == nil)
        #expect(LiteSites.unusable(empty, params: ["ids": "1"]) != nil)
        #expect(LiteSites.unusable(item, params: ["ids": "1"]) == nil)
        #expect(LiteSites.unusable(["parse": .number(0), "url": .string("")], params: ["play": "x"]) != nil)
        #expect(LiteSites.unusable(["parse": .number(0), "url": .string("https://a/b.m3u8")], params: ["play": "x"]) == nil)
    }

    @Test func fallbackCoolsDownPerSource() async {
        let fallback = LiteFallback()
        #expect(await fallback.prefersPort("a"))
        await fallback.record("a")
        #expect(await !fallback.prefersPort("a"))
        #expect(await fallback.prefersPort("b"))
    }
}
