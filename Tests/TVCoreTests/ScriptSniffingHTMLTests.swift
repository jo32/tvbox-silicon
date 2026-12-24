import Foundation
import Testing
@testable import TVCore

@Test func scriptSniffingRejectsHTMLThatDisplaysPythonImports() {
    for snippet in ["from base.spider import Spider", "    import base.spider", "from base import spider"] {
        // A documentation or error page may have source text beginning a fresh line inside pre.
        let page = "\u{FEFF}\n  <html><body><pre>\n\(snippet)\n</pre></body></html>"
        #expect(Site.sniffedRuntime(Data(page.utf8)) == nil)
    }
    let python = "# Example\nfrom base.spider import Spider\n"
    #expect(Site.sniffedRuntime(Data(python.utf8)) == .python)
    let javascript = "globalThis.__JS_SPIDER__ = { homeContent() {}, detailContent() {} }"
    #expect(Site.sniffedRuntime(Data(javascript.utf8)) == .javascript)
}
