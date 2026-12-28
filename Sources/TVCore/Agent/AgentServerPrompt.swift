import Foundation

/// Where `AgentServer` can be reached on this device.
public struct AgentServerAddresses: Equatable, Sendable {
    /// This device's address in the viewer's Tailscale network, while Tailscale is connected.
    public var tailnet: String?
    /// Its addresses on the Wi-Fi or the wire, the usual one first.
    public var local: [String]
    public init(tailnet: String? = nil, local: [String] = []) { self.tailnet = tailnet; self.local = local }

    public static func url(_ host: String, port: UInt16 = AgentServer.port) -> String { "http://\(host):\(port)/mcp" }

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

    /// Tailscale is a tunnel (`utun`) with an address in 100.64.0.0/10; `bridge100` is the device's own hotspot.
    static func sort(_ found: [(name: String, address: String)]) -> AgentServerAddresses {
        var result = AgentServerAddresses()
        for (name, address) in found.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            let parts = address.split(separator: ".").compactMap { UInt8($0) }
            guard parts.count == 4 else { continue }
            if name.hasPrefix("utun") { if parts[0] == 100, parts[1] & 0xC0 == 64 { result.tailnet = result.tailnet ?? address } }
            // 169.254 is what a port without a network gives itself.
            else if name.hasPrefix("en") || name == "bridge100", parts[0] != 169 { result.local.append(address) }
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
        for (name, words) in ["title": "Connect Agents", "about": "Paste the prompt to your agent, such as Claude Code, Codex or Cursor, on a computer in the same Wi-Fi or Tailscale network. It holds the key to this app: give it only to your own agent.",
                              "copy": "Copy Prompt", "copied": "Copied"] {
            page = page.replacingOccurrences(of: "{{\(name)}}", with: LANDrop.escape(L10n.text(words)))
        }
        return page.replacingOccurrences(of: "{{language}}", with: L10n.resolvedLanguage()).replacingOccurrences(of: "\"{{prompt}}\"", with: text)
    }

    public static func link(host: String, key: String, hosts: [String]) -> String {
        "http://\(host):\(AgentServer.port)/connect#\(key),\(hosts.joined(separator: ","))"
    }
}
