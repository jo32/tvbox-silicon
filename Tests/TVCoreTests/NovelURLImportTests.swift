import Foundation
import Testing
@testable import TVCore

private func source(_ key: String, _ name: String) -> NovelSource {
    NovelSource(object: ["bookSourceUrl": key, "bookSourceName": name, "searchUrl": "https://example.test/search"])!
}

/// #7640: a pasted book address is kept only as a plain HTTP/HTTPS address — userinfo and the
/// fragment come off, other schemes and sign-in tokens are refused instead of stored.
@Test func pastedAddressIsSanitized() throws {
    #expect(try NovelURLImport.sanitized("  https://www.example.test/book/1.html#chapter  ") == "https://www.example.test/book/1.html")
    #expect(try NovelURLImport.sanitized("https://reader:secret@www.example.test/book/1.html") == "https://www.example.test/book/1.html")
    #expect(try NovelURLImport.sanitized("http://www.example.test/book?id=7&author=8") == "http://www.example.test/book?id=7&author=8")
    #expect(throws: TVError.self) { try NovelURLImport.sanitized("file:///etc/passwd") }
    #expect(throws: TVError.self) { try NovelURLImport.sanitized("javascript:alert(1)") }
    #expect(throws: TVError.self) { try NovelURLImport.sanitized("www.example.test/book/1.html") }
    #expect(throws: TVError.self) { try NovelURLImport.sanitized("https://www.example.test/book?access_token=abc") }
    #expect(throws: TVError.self) { try NovelURLImport.sanitized("https://www.example.test/book#token=abc") }
    #expect(throws: TVError.self) { try NovelURLImport.sanitized("https://www.example.test/a b") }
}

/// #7640: the source for a pasted address is picked by host — exact first, then the same site
/// under a `www.` / `m.` prefix — and an unrelated site matches nothing.
@Test func sourceIsPickedByHost() {
    let sources = [
        source("https://other.test", "Other"),
        source("https://m.example.test", "Mobile"),
        source("https://www.example.test", "Main"),
        source("https://books.example.test", "Books"),
    ]
    let picked = NovelURLImport.sources(for: "https://www.example.test/book/1.html", in: sources)
    #expect(picked.map(\.name) == ["Main", "Mobile", "Books"])
    #expect(NovelURLImport.sources(for: "https://unrelated.test/book/1.html", in: sources).isEmpty)
}
