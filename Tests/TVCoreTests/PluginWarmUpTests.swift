import Foundation
import Testing
@testable import TVCore

struct PluginWarmUpTests {
    @Test func onlySourcesRunningAJarSpiderAreOpenedAhead() throws {
        let config = try Subscription.parse(Data(#"""
        {"spider":"https://a.example/shared.jar;md5;00",
         "sites":[{"key":"jar","api":"csp_Alpha","type":3},
                  {"key":"own","api":"csp_Beta","type":3,"jar":"./own.jar"},
                  {"key":"hidden","api":"csp_Gamma","type":3,"hide":1},
                  {"key":"api","api":"https://a.example/api","type":1},
                  {"key":"js","api":"https://a.example/x.js","type":3},
                  {"key":"py","api":"https://a.example/x.py","type":3}]}
        """#.utf8), origin: URL(string: "https://a.example/tv.json")!)
        let opened = config.sites.filter(PluginWarmUp.eligible).map(\.key)
        // A source TVBox hides can still be the one the viewer watched last.
        #expect(opened == ["jar", "own", "hidden"])
    }

    @Test func warmUpWaitsForAFreeNetworkAndDevice() {
        let free = PluginWarmUp.Conditions(lowPower: false, thermal: .fair, availableMemory: 900 << 20, metered: false)
        #expect(free.allowsWarmUp)
        var cellular = free; cellular.metered = true
        #expect(!cellular.allowsWarmUp, "cellular, a hotspot or Low Data Mode: a spider's init may download its helper")
        var saving = free; saving.lowPower = true
        #expect(!saving.allowsWarmUp, "Low Power Mode")
        var hot = free; hot.thermal = .serious
        #expect(!hot.allowsWarmUp, "the device is hot")
        var tight = free; tight.availableMemory = 300 << 20
        #expect(!tight.allowsWarmUp, "memory is short for the JVM")
    }

    @Test func aWarmUpIsItsOwnKindOfRequest() {
        #expect(EmbeddedJarHost.kind([EmbeddedJarHost.warmParameter: "true"]) == "warm")
        // Not a home page: an empty answer to it says nothing about the source (`PluginAnswers`).
        #expect(PluginAnswers(defaults: UserDefaults(suiteName: "PluginWarmUpTests")!)
            .record(source: "s", params: [EmbeddedJarHost.warmParameter: "true"], answer: [:]) == nil)
    }
}
