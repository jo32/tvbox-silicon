import Foundation

/// Where `AgentServer` can be reached on this device.
public struct AgentServerAddresses: Equatable, Sendable {
    /// Its addresses on the Wi-Fi or the wire, the usual one first.
    public var local: [String]
    public init(local: [String] = []) { self.local = local }

    public static func url(_ host: String, port: UInt16 = AgentServer.port) -> String { "http://\(host):\(port)/mcp" }
    /// An address agents find an app at (the Wi-Fi's, the tunnel's, the relay's), as in a prompt just copied: never a source.
    public static func isAgentAddress(_ url: URL) -> Bool { url.path().hasSuffix("/mcp") }

    public static func current() -> AgentServerAddresses {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return AgentServerAddresses() }
        defer { freeifaddrs(list) }
        var found: [(name: String, address: String)] = [], next = list
        while let item = next?.pointee {
            next = item.ifa_next
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), item.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr.s_addr) { [UInt8]($0) } }
            found.append((String(cString: item.ifa_name), bytes.map(String.init).joined(separator: ".")))
        }
        return sort(found)
    }

    /// The Wi-Fi and the wire (`en`), not a VPN's tunnel or cellular; `bridge100` is the device's own hotspot.
    static func sort(_ found: [(name: String, address: String)]) -> AgentServerAddresses {
        var result = AgentServerAddresses()
        // en2 before en10. Not by the language's rules: loading those took processor time from a launch in the background,
        // which iOS ends after a few seconds of it (a543016478d7).
        for (name, address) in found.sorted(by: { ($0.name.utf8.count, $0.name) < ($1.name.utf8.count, $1.name) }) {
            let parts = address.split(separator: ".").compactMap { UInt8($0) }
            guard parts.count == 4 else { continue }
            // 169.254 is what a port without a network gives itself.
            if name.hasPrefix("en") || name == "bridge100", parts[0] != 169 { result.local.append(address) }
        }
        // en before bridge100, whatever their letters say.
        if let hotspot = found.first(where: { $0.name == "bridge100" })?.address, let index = result.local.firstIndex(of: hotspot) {
            result.local.append(result.local.remove(at: index))
        }
        return result
    }
}

/// What an agent on a computer is given: what to do, and a script of plain Python that reaches this device
/// (ScriptAssets/agent).
public enum AgentServerPrompt {
    private static func asset(_ name: String) -> String { ScriptAssets.bundled("assets://agent/" + name) ?? "" }

    /// `cable`: this is an iPhone or iPad, which a computer can also reach over USB.
    public static func text(device: String, key: String, hosts: [String], cable: Bool) -> String {
        template(device: device, cable: cable)
            .replacingOccurrences(of: "{{key}}", with: key).replacingOccurrences(of: "{{hosts}}", with: hosts.joined(separator: " "))
    }

    private static func template(device: String, cable: Bool) -> String {
        asset("prompt.md").replacingOccurrences(of: "{{script}}", with: asset("yingxia.py").trimmingCharacters(in: .newlines))
            .replacingOccurrences(of: "{{device}}", with: device).replacingOccurrences(of: "{{cable}}", with: cable ? "yes" : "")
    }

    /// The page a phone opens from Apple TV's QR code. The key and addresses come after the link's `#`, which browsers
    /// keep to themselves, so neither the page nor the request for it holds them.
    public static func page(device: String) -> String {
        // `</` would end the script element the text is in.
        let text = JSONValue.string(template(device: device, cable: false)).jsonText.replacingOccurrences(of: "</", with: "<\\/")
        var page = asset("connect.html")
        for (name, words) in ["title": "Connect Agents", "about": "Paste the prompt to your agent, such as Claude Code, Codex or Cursor, on your computer. It holds the key to this app: give it only to your own agent.",
                              "copy": "Copy Prompt", "copied": "Copied"] {
            page = page.replacingOccurrences(of: "{{\(name)}}", with: LANDrop.escape(L10n.text(words)))
        }
        return page.replacingOccurrences(of: "{{language}}", with: L10n.resolvedLanguage()).replacingOccurrences(of: "\"{{prompt}}\"", with: text)
    }

    public static func link(host: String, key: String, hosts: [String]) -> String {
        "http://\(host):\(AgentServer.port)/connect#\(key),\(hosts.joined(separator: ","))"
    }
}
