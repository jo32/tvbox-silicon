import Foundation

/// The language the assistant's microphone listens in (#3932), and how what it hears joins the message.
public enum SpeechLanguage {
    /// The recognizer's locale for the app's language (`zh-Hans`, `ja`, …): the device's own region when the recognizer
    /// knows it in that language (Chinese in Hong Kong is zh-HK), else the language's usual one (zh-Hans is zh-CN,
    /// zh-Hant zh-TW). Identifiers may use `_` or `-`.
    public static func identifier(appLanguage: String, current: String, supported: [String]) -> String {
        func normal(_ text: String) -> String { text.replacingOccurrences(of: "_", with: "-").lowercased() }
        let known = Dictionary(supported.map { (normal($0), $0) }, uniquingKeysWith: { first, _ in first })
        let app = normal(appLanguage)
        let usual: [String: String] = ["zh-hans": "zh-CN", "zh-hant": "zh-TW", "zh": "zh-CN", "ja": "ja-JP", "ko": "ko-KR", "en": "en-US"]
        let language = app.split(separator: "-").first.map(String.init) ?? app
        // The region of the device's own locale ("zh_HK", "en_GB@calendar=…").
        let region = normal(current).split(separator: "@").first.map(String.init)?.split(separator: "-").last.map(String.init)
        if let region, region.count == 2 {
            let script = app == "zh-hant" ? ["hk", "tw", "mo"] : app == "zh-hans" ? ["cn", "sg"] : nil
            if script == nil || script!.contains(region), let found = known[language + "-" + region] { return found }
        }
        if let usual = usual[app] ?? usual[language] { return known[normal(usual)] ?? usual }
        return known[app] ?? appLanguage
    }

    /// What was typed, then what was heard: a space between them, none after Chinese, Japanese or Korean text.
    public static func joined(_ typed: String, _ heard: String) -> String {
        guard let last = typed.unicodeScalars.last else { return heard }
        let wide = (0x2E80...0x9FFF).contains(last.value) || (0xAC00...0xD7AF).contains(last.value) || (0xFF00...0xFFEF).contains(last.value)
        return typed + (wide ? "" : " ") + heard
    }
}
