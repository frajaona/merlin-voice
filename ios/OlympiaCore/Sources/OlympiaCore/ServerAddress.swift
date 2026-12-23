import Foundation

/// Turns what someone types in Settings ("192.168.1.20", "thor.local:7860",
/// a full URL) into the bot's base URL. Merlin Voice listens on HTTPS :7860.
public enum ServerAddress {
    public static let defaultPort = 7860

    public static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty
        else { return nil }
        components.scheme = scheme
        if components.port == nil { components.port = defaultPort }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }
}
