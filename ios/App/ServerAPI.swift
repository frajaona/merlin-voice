import CryptoKit
import Foundation
import OlympiaCore
import Security

enum LinkError: Error, Equatable {
    case notConfigured
    case microphoneDenied
    case unauthorized
    /// The server's certificate is neither trusted by iOS nor the one this
    /// app was told to trust. Carries what the server presented.
    case untrustedCertificate(fingerprint: String)
    case unreachable(String)
    case server(Int, String?)
    case negotiation(String)
    case timeout

    /// Retrying by itself cannot fix these: someone has to act.
    var needsAttention: Bool {
        switch self {
        case .notConfigured, .microphoneDenied, .unauthorized, .untrustedCertificate: return true
        case .unreachable, .server, .negotiation, .timeout: return false
        }
    }

    var message: String {
        switch self {
        case .notConfigured: return "serveur ou token manquant"
        case .microphoneDenied: return "micro refusé — Réglages iOS › Olympia"
        case .unauthorized: return "token refusé"
        case .untrustedCertificate: return "certificat du serveur inconnu"
        case .unreachable(let detail): return "serveur injoignable — \(detail)"
        case .server(let code, let detail): return detail ?? "erreur serveur \(code)"
        case .negotiation(let detail): return "liaison refusée — \(detail)"
        case .timeout: return "le serveur ne répond pas"
        }
    }
}

/// The bot's HTTP surface: `/api/offer` (WebRTC signalling), `/api/stop`,
/// `/api/resume`, `/api/workshop`. The Bearer token only ever travels over a connection whose
/// certificate iOS trusts, or whose exact certificate the user approved in
/// the app (the Mac serves a locally-issued certificate, see `cert.pem`).
final class ServerAPI: NSObject, URLSessionDelegate, @unchecked Sendable {
    struct Answer {
        var sdp: String
        var type: String
        var pcID: String?
    }

    private let lock = NSLock()
    private var trusted: [String: String] = [:]
    private var presented: [String: String] = [:]
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()
    /// For the one call that waits on real work: a tool being tried, which
    /// the server lets run for a minute.
    private lazy var patient: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 80
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    // MARK: Certificate trust

    static func pinKey(for base: URL) -> String {
        "pin.\(base.host ?? "?"):\(base.port ?? ServerAddress.defaultPort)"
    }

    /// The fingerprint the user approved for this server, if any.
    static func storedPin(for base: URL) -> String? {
        UserDefaults.standard.string(forKey: pinKey(for: base))
    }

    static func storePin(_ fingerprint: String?, for base: URL) {
        UserDefaults.standard.set(fingerprint, forKey: pinKey(for: base))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust
        else { return completionHandler(.performDefaultHandling, nil) }

        if SecTrustEvaluateWithError(trust, nil) {
            return completionHandler(.performDefaultHandling, nil)
        }
        let host = "\(space.host):\(space.port)"
        guard let fingerprint = Self.fingerprint(of: trust) else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        lock.lock()
        presented[host] = fingerprint
        let approved = trusted[host]
        lock.unlock()
        if approved == fingerprint {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// SHA-256 of the leaf certificate, formatted like
    /// `openssl x509 -noout -fingerprint -sha256`.
    private static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first
        else { return nil }
        let digest = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
        return digest.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    // MARK: Requests

    func offer(base: URL, token: String, sdp: String, type: String, lang: String, identity: String?) async throws -> Answer {
        var body: [String: Any] = ["sdp": sdp, "type": type, "pc_id": NSNull(), "lang": lang]
        // A session for one person: the server answers that voice only, and
        // what is typed is theirs. An unknown name is refused (404).
        if let identity { body["identity"] = identity }
        let json = try await post(base: base, path: "/api/offer", token: token, body: body)
        guard let answerSDP = json["sdp"] as? String, let answerType = json["type"] as? String else {
            throw LinkError.negotiation("réponse inattendue du serveur")
        }
        return Answer(sdp: answerSDP, type: answerType, pcID: json["pc_id"] as? String)
    }

    @discardableResult
    func post(base: URL, path: String, token: String, body: [String: Any]?, patient: Bool = false) async throws -> [String: Any] {
        try await send("POST", base: base, path: path, token: token, body: body, patient: patient)
    }

    func get(base: URL, path: String, token: String) async throws -> [String: Any] {
        try await send("GET", base: base, path: path, token: token, body: nil)
    }

    private func send(_ method: String, base: URL, path: String, token: String, body: [String: Any]?,
                      patient: Bool = false) async throws -> [String: Any] {
        guard let url = URL(string: path, relativeTo: base) else { throw LinkError.notConfigured }
        let host = "\(base.host ?? "?"):\(base.port ?? ServerAddress.defaultPort)"
        lock.withLock {
            trusted[host] = Self.storedPin(for: base)
            presented[host] = nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await (patient ? self.patient : session).data(for: request)
        } catch {
            let (seen, approved) = lock.withLock { (presented[host], trusted[host]) }
            if let seen, seen != approved { throw LinkError.untrustedCertificate(fingerprint: seen) }
            if (error as? URLError)?.code == .timedOut { throw LinkError.timeout }
            throw LinkError.unreachable(error.localizedDescription)
        }

        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let http = response as? HTTPURLResponse else { throw LinkError.negotiation("réponse non HTTP") }
        switch http.statusCode {
        case 200..<300: return json
        case 401: throw LinkError.unauthorized
        default: throw LinkError.server(http.statusCode, json["detail"] as? String)
        }
    }
}

/// The access token lives in the Keychain, never in preferences or files.
enum Keychain {
    private static let service = "com.merlin.olympia"

    static func read(_ account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func write(_ value: String, account: String) {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(match as CFDictionary)
        guard !value.isEmpty else { return }
        var item = match
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}
