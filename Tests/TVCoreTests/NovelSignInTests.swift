import Foundation
import Testing
@testable import TVCore

/// A Legado source with a sign-in form (#970): its form, a button's script, a wrong and a right password, the token
/// login() keeps for the source's requests, and signing out. Everything stays in the engine; no network.
@Test func novelSourceSignsInWithItsForm() async throws {
    prepareNovelSignInTests()
    let form = #"[{"name":"账号","type":"text"},{"name":"密码","type":"password"},{"name":"线路","type":"select","chars":["A","B"]},"#
        + #"{"name":"发送验证码","type":"button","action":"java.toast('code for ' + result.get('账号')); java.upLoginData({'线路': 'B'})"},{"name":"说明","type":"label"}]"#
    let login = """
    function login() {
        var info = source.getLoginInfoMap();
        if (info['密码'] !== 'secret') throw '密码错误';
        source.putLoginHeader(JSON.stringify({ Authorization: 'Bearer ' + info.get('账号') }));
        java.toast('登录成功');
    }
    """
    let key = "https://signin-\(UUID().uuidString.prefix(8)).example"
    let source = try #require(NovelSource(object: ["bookSourceUrl": key, "bookSourceName": "Sign-in test", "loginUi": form, "loginUrl": login]))
    #expect(source.signsIn)
    let runtime = NovelRuntime.shared

    var shown = try await runtime.signInForm(source)
    #expect(shown.rows.map(\.type) == ["text", "password", "select", "button", "label"])
    #expect(shown.values == ["账号": "", "密码": "", "线路": "A"])
    #expect(!shown.signedIn && shown.web == nil)

    var values = shown.values
    values["账号"] = "me"
    let pressed = try await runtime.signInAction(source, values: values, action: try #require(shown.rows[3].action))
    #expect(pressed.said == ["code for me"])
    #expect(pressed.values?["线路"] == "B")

    values["密码"] = "wrong"
    await #expect { try await runtime.signIn(source, values: values) } throws: { "\($0.localizedDescription)".contains("密码错误") }
    values["密码"] = "secret"
    #expect(try await runtime.signIn(source, values: values).said == ["登录成功"])
    shown = try await runtime.signInForm(source)
    #expect(shown.signedIn && shown.values["账号"] == "me")
    #expect(NovelStore.logins.values(for: key)["info"]?.contains("secret") == true)
    try await Task.sleep(for: .milliseconds(300))
    let profiles = try FileManager.default.contentsOfDirectory(at: NovelRuntime.profiles, includingPropertiesForKeys: nil)
    #expect(try profiles.allSatisfy { !String(decoding: try Data(contentsOf: $0), as: UTF8.self).contains("secret") })
    // The token goes with the source's requests.
    let header = try await runtime.signInAction(source, values: shown.values, action: "java.toast(source.getHeaderMap(true).Authorization)")
    #expect(header.said == ["Bearer me"])

    try await runtime.signOut(source)
    shown = try await runtime.signInForm(source)
    #expect(!shown.signedIn && shown.values["账号"] == "")
    #expect(NovelStore.logins.values(for: key).isEmpty)
}

/// A source whose `loginUrl` is a web page signs in there; the page's cookies then go with its requests.
@Test func novelSourceSignsInOnItsWebsite() async throws {
    prepareNovelSignInTests()
    let host = "web-\(UUID().uuidString.prefix(8).lowercased()).example"
    let source = try #require(NovelSource(object: ["bookSourceUrl": "https://\(host)", "bookSourceName": "Web sign-in", "loginUrl": "https://\(host)/login.php"]))
    #expect(source.signsIn)
    let runtime = NovelRuntime.shared
    var shown = try await runtime.signInForm(source)
    #expect(shown.rows.isEmpty && shown.web == "https://\(host)/login.php" && !shown.signedIn)
    try await runtime.keepSignInCookies(source, page: "https://\(host)/login.php", cookies: "sid=1; user=me")
    shown = try await runtime.signInForm(source)
    #expect(shown.signedIn)
    let sent = try await runtime.signInAction(source, values: [:], action: "java.toast(cookie.getCookie('https://www.\(host)/book/1'))")
    #expect(sent.said.first?.contains("sid=1") == true)
    try await runtime.signOut(source)
    shown = try await runtime.signInForm(source)
    #expect(!shown.signedIn)
    let after = try await runtime.signInAction(source, values: [:], action: "java.toast(cookie.getCookie('https://\(host)/') || 'none')")
    #expect(after.said == ["none"])
}

@Test func novelSourceSavesExploreFiltersAndOpensItsLoginBrowser() async throws {
    prepareNovelSignInTests()
    let host = "filters-\(UUID().uuidString.prefix(8).lowercased()).example"
    let page = "https://login.\(host)/main/writer/login"
    let form = #"[{"name":"状态","type":"select","chars":["全部","已完结"]},{"name":"网页登录","type":"button","action":"webLogin()"}]"#
    let source = try #require(NovelSource(object: [
        "bookSourceUrl": "https://\(host)", "loginUi": form,
        "loginUrl": "function login() { java.toast('筛选已保存'); }\nfunction webLogin() { java.startBrowserAwait('\(page)', '登录'); }",
        "exploreUrl": #"@js:JSON.stringify([{title: source.getLoginInfoMap().get('状态') || '全部', url: '/books'}])"#,
    ]))
    let runtime = NovelRuntime.shared
    let shown = try await runtime.signInForm(source)
    #expect(try await runtime.exploreKinds(source).map(\.title) == ["全部"])
    let values = ["状态": "已完结"]
    #expect(try await runtime.signIn(source, values: values).said == ["筛选已保存"])
    #expect(try await runtime.exploreKinds(source).map(\.title) == ["已完结"])
    let saved = try await runtime.signInForm(source)
    #expect(saved.values == values && !saved.signedIn)

    let action = try #require(shown.rows.last?.action)
    let tapped = try await runtime.signInAction(source, values: values, action: action)
    #expect(tapped.browser == page && tapped.open == nil && tapped.said.isEmpty)
    try await runtime.keepSignInCookies(source, page: page, cookies: "sid=1")
    #expect(try await runtime.signInForm(source).signedIn)
    let cookieCheck = "java.toast(cookie.getCookie('https://\(host)/book/1') || 'none')"
    #expect(try await runtime.signInAction(source, values: [:], action: cookieCheck).said == ["sid=1"])
    try await runtime.signOut(source)
    #expect(try await runtime.signInAction(source, values: [:], action: cookieCheck).said == ["none"])
}

/// A sign-in button that opens the page, waits for it and then reads its cookies (#6975): the page is shown, and the rest
/// of the script runs after Done there, without repeating what came before it.
@Test func novelSourceSignInScriptGoesOnAfterItsPage() async throws {
    prepareNovelSignInTests()
    let host = "waits-\(UUID().uuidString.prefix(8).lowercased()).example"
    let page = "https://\(host)/login"
    let source = try #require(NovelSource(object: [
        "bookSourceUrl": "https://\(host)", "loginUi": #"[{"name":"登录","type":"button","action":"webLogin()"}]"#,
        "loginUrl": "function webLogin() {\n  source.put('taps', String(Number(source.get('taps') || 0) + 1));\n  java.toast('请登录');\n"
            + "  java.startBrowserAwait('\(page)', '登录', false);\n  source.putLoginHeader(JSON.stringify({ Cookie: cookie.getCookie('\(page)') }));\n"
            + "  java.toast('登录成功 ' + source.get('taps'));\n}",
    ]))
    let runtime = NovelRuntime.shared
    let tapped = try await runtime.signInAction(source, values: [:], action: "webLogin()")
    #expect(tapped.browser == page && tapped.said == ["请登录"])
    let done = try await runtime.keepSignInCookies(source, page: page, cookies: "sid=1")
    #expect(done.browser == nil && done.said == ["登录成功 1"])
    #expect(try await runtime.signInAction(source, values: [:], action: "java.toast(source.getHeaderMap(true).Cookie)").said == ["sid=1"])
}

/// An explore list built by script may fetch a URL with `{{page}}` in it before any page is asked for: as in Legado,
/// `page` is there (null, so empty in the URL), not a "page is not defined" error that left the source with no lists (#6616).
@Test func novelExploreScriptFetchesAPageTemplateWithoutAPage() async throws {
    prepareNovelSignInTests()
    let host = "explore-\(UUID().uuidString.prefix(8).lowercased()).invalid"
    let source = try #require(NovelSource(object: [
        "bookSourceUrl": "https://\(host)", "bookSourceName": "Explore page",
        "exploreUrl": "@js:\nconst answer = String(java.ajax('https://\(host)/search?sort=latest&page={{page}}'));\n"
            + "JSON.stringify([{title: /is not defined/.test(answer) ? 'undefined page' : 'fetched', url: '/latest?page={{page}}'}])",
    ]))
    #expect(try await NovelRuntime.shared.exploreKinds(source).map(\.title) == ["fetched"])
}

/// Profiles in a temporary folder, logins in memory rather than the Keychain.
private func prepareNovelSignInTests() {
    if NovelRuntime.profilesRoot == nil {
        NovelRuntime.profilesRoot = FileManager.default.temporaryDirectory.appendingPathComponent("novel-signin-tests-\(UUID().uuidString)")
    }
    if !(NovelStore.logins is MemorySubtitleCredentials) { NovelStore.logins = MemorySubtitleCredentials() }
}

/// A source without a form or a sign-in page has nothing to ask (a login script alone, as in Legado).
@Test func novelSourceWithoutSignIn() throws {
    let plain = try #require(NovelSource(object: ["bookSourceUrl": "https://plain.example", "loginUi": "[ ]", "loginUrl": ""]))
    #expect(!plain.signsIn)
    let script = try #require(NovelSource(object: ["bookSourceUrl": "https://script.example", "loginUrl": "function login() { }"]))
    #expect(!script.signsIn)
}

/// Sources that write the sign-in form as a JSON array itself, or the sign-in page relative to the source,
/// still get a sign-in entry and a resolved page (#7323).
@Test func novelSourceSignInRelativePageAndArrayForm() async throws {
    prepareNovelSignInTests()
    let host = "relative-\(UUID().uuidString.prefix(8).lowercased()).example"
    let relative = try #require(NovelSource(object: ["bookSourceUrl": "https://\(host)/books", "loginUrl": "/login.php"]))
    #expect(relative.signsIn)
    #expect(try await NovelRuntime.shared.signInForm(relative).web == "https://\(host)/login.php")
    let options = try #require(NovelSource(object: ["bookSourceUrl": "https://\(host)", "loginUrl": "https://\(host)/login,{\"headers\":{\"Referer\":\"https://\(host)/\"}}"]))
    #expect(options.signsIn)
    #expect(try await NovelRuntime.shared.signInForm(options).web == "https://\(host)/login")
    let form = try #require(NovelSource(object: [
        "bookSourceUrl": "https://\(host)", "loginUi": [["name": "账号", "type": "text"]],
        "loginUrl": "function login() { }",
    ]))
    #expect(form.signsIn)
    #expect(try await NovelRuntime.shared.signInForm(form).rows.map(\.name) == ["账号"])
}
