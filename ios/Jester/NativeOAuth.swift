import CryptoKit
import Foundation
import Security

enum NativeAuthError: LocalizedError {
    case configuration, invalidCallback, invalidIdentity, invalidResponse, unavailable
    case storage(OSStatus)

    var errorDescription: String? {
        switch self {
        case .configuration: "This build is missing its Jester sign-in configuration."
        case .invalidCallback, .invalidIdentity: "Jester could not verify your sign-in. Try again."
        case .invalidResponse, .unavailable: "Jester could not reach sign-in or received an unexpected response. Try again."
        case .storage: "Jester could not access its saved sign-in on this device. Try again."
        }
    }
}

struct NativeCredentials: Codable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    let subject: String
}

struct NativeOAuth: Sendable {
    let configuration: NativeAuthConfiguration
    let clientID: String
    let transport: any HTTPTransport
    var now: @Sendable () -> Date = { .now }

    struct Authorization {
        let url: URL
        let state: String
        let nonce: String
        let verifier: String
    }

    func authorization() throws -> Authorization {
        let state = try randomValue()
        let nonce = try randomValue()
        let verifier = try randomValue()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var url = URLComponents(url: endpoint("/oauth/v2/authorize"), resolvingAgainstBaseURL: false)!
        url.percentEncodedQuery = encoded([
            ("response_type", "code"), ("client_id", clientID),
            ("redirect_uri", configuration.callback.absoluteString),
            ("scope", configuration.scopes.joined(separator: " ")),
            ("state", state), ("nonce", nonce), ("code_challenge", challenge),
            ("code_challenge_method", "S256")
        ])
        guard let target = url.url else { throw NativeAuthError.configuration }
        return Authorization(url: target, state: state, nonce: nonce, verifier: verifier)
    }

    func exchange(_ callback: URL, authorization: Authorization) async throws -> NativeCredentials {
        let code = try authorizationCode(callback, state: authorization.state)
        let started = now()
        let response = try await tokens([
            ("grant_type", "authorization_code"), ("code", code),
            ("redirect_uri", configuration.callback.absoluteString),
            ("code_verifier", authorization.verifier)
        ])
        do {
            guard let idToken = response.idToken, let refreshToken = response.refreshToken,
                  !refreshToken.isEmpty else { throw NativeAuthError.invalidResponse }
            let subject = try await validateIdentity(idToken, nonce: authorization.nonce, accessToken: response.accessToken)
            return NativeCredentials(accessToken: response.accessToken, refreshToken: refreshToken,
                                     expiresAt: started.addingTimeInterval(response.expiresIn), subject: subject)
        } catch {
            if let token = response.refreshToken { await revoke(token) }
            throw error
        }
    }

    func refresh(_ current: NativeCredentials) async throws -> NativeCredentials {
        let started = now()
        let response = try await tokens([
            ("grant_type", "refresh_token"), ("refresh_token", current.refreshToken)
        ])
        return NativeCredentials(accessToken: response.accessToken, refreshToken: response.refreshToken ?? current.refreshToken,
                                 expiresAt: started.addingTimeInterval(response.expiresIn), subject: current.subject)
    }

    func revoke(_ token: String) async {
        _ = try? await transport.send(form("/oauth/v2/revoke", [
            ("token", token), ("token_type_hint", "refresh_token")
        ]))
    }

    private func authorizationCode(_ callback: URL, state: String) throws -> String {
        guard var received = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              received.fragment == nil else { throw NativeAuthError.invalidCallback }
        let fields = received.queryItems ?? []
        received.query = nil
        guard received.url?.absoluteString == configuration.callback.absoluteString,
              Set(fields.map(\.name)).count == fields.count,
              fields.first(where: { $0.name == "state" })?.value == state else {
            throw NativeAuthError.invalidCallback
        }
        // Zitadel does not currently advertise RFC 9207. An issuer parameter,
        // when sent, must match. The signed ID token always supplies the issuer.
        if let issuer = fields.first(where: { $0.name == "iss" }),
           issuer.value != configuration.issuer.absoluteString { throw NativeAuthError.invalidCallback }
        if let error = fields.first(where: { $0.name == "error" }) {
            if error.value == "access_denied" { throw CancellationError() }
            throw NativeAuthError.invalidCallback
        }
        guard let code = fields.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw NativeAuthError.invalidCallback
        }
        return code
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: TimeInterval
        let tokenType: String
    }

    private func tokens(_ fields: [(String, String)]) async throws -> TokenResponse {
        let (data, response) = try await transport.send(form("/oauth/v2/token", fields))
        if response.statusCode == 400, fields.contains(where: { $0 == ("grant_type", "refresh_token") }) {
            struct OAuthError: Decodable { let error: String }
            if (try? JSONDecoder().decode(OAuthError.self, from: data))?.error == "invalid_grant" {
                throw JesterError.signedOut
            }
        }
        guard response.statusCode == 200 else { throw NativeAuthError.unavailable }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let value = try? decoder.decode(TokenResponse.self, from: data),
              value.tokenType.lowercased() == "bearer", value.expiresIn.isFinite, value.expiresIn > 0,
              value.accessToken.range(of: "^[A-Za-z0-9._~+/-]+=*\\z", options: .regularExpression) != nil,
              value.refreshToken?.isEmpty != true else { throw NativeAuthError.invalidResponse }
        return value
    }

    private func endpoint(_ path: String) -> URL {
        URL(string: path, relativeTo: configuration.issuer)!.absoluteURL
    }

    private func form(_ path: String, _ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(encoded(fields + [("client_id", clientID)]).utf8)
        return request
    }

    private func encoded(_ fields: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
    }

    private func randomValue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw NativeAuthError.unavailable
        }
        return Data(bytes).base64URL
    }

    private struct JWTHeader: Decodable {
        let alg: String
        let kid: String
        let crit: [String]?
    }

    private struct Claims: Decodable {
        let iss: String
        let sub: String
        let aud: [String]
        let azp: String?
        let exp: TimeInterval
        let iat: TimeInterval
        let nbf: TimeInterval?
        let nonce: String
        let atHash: String?

        enum CodingKeys: String, CodingKey { case iss, sub, aud, azp, exp, iat, nbf, nonce, atHash = "at_hash" }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            iss = try fields.decode(String.self, forKey: .iss)
            sub = try fields.decode(String.self, forKey: .sub)
            if let audience = try? fields.decode(String.self, forKey: .aud) { aud = [audience] }
            else { aud = try fields.decode([String].self, forKey: .aud) }
            azp = try fields.decodeIfPresent(String.self, forKey: .azp)
            exp = try fields.decode(TimeInterval.self, forKey: .exp)
            iat = try fields.decode(TimeInterval.self, forKey: .iat)
            nbf = try fields.decodeIfPresent(TimeInterval.self, forKey: .nbf)
            nonce = try fields.decode(String.self, forKey: .nonce)
            atHash = try fields.decodeIfPresent(String.self, forKey: .atHash)
        }
    }

    private struct KeySet: Decodable {
        struct Key: Decodable {
            let kid: String
            let kty: String
            let alg: String?
            let use: String?
            let key_ops: [String]?
            let n: String?
            let e: String?
        }

        let keys: [Key]
    }

    private func validateIdentity(_ token: String, nonce: String, accessToken: String) async throws -> String {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let decoder = JSONDecoder()
        guard parts.count == 3, let headerData = Data(base64URL: parts[0]),
              let header = try? decoder.decode(JWTHeader.self, from: headerData),
              header.alg == "RS256", !header.kid.isEmpty, header.crit == nil,
              let claimsData = Data(base64URL: parts[1]),
              let claims = try? decoder.decode(Claims.self, from: claimsData),
              let signature = Data(base64URL: parts[2]) else { throw NativeAuthError.invalidIdentity }

        var request = URLRequest(url: endpoint("/oauth/v2/keys"))
        request.httpShouldHandleCookies = false
        let (data, response) = try await transport.send(request)
        guard response.statusCode == 200, let keys = try? decoder.decode(KeySet.self, from: data)
        else { throw NativeAuthError.unavailable }
        let matches = keys.keys.filter {
            $0.kid == header.kid && $0.kty == "RSA" && ($0.alg == nil || $0.alg == "RS256")
                && ($0.use == nil || $0.use == "sig") && ($0.key_ops?.contains("verify") ?? true)
        }
        guard matches.count == 1, let key = matches.first,
              let modulus = key.n.flatMap(Data.init(base64URL:)),
              let exponent = key.e.flatMap(Data.init(base64URL:)),
              let publicKey = Self.rsaKey(modulus: modulus, exponent: exponent),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil)
        else { throw NativeAuthError.invalidIdentity }

        let instant = now().timeIntervalSince1970
        guard claims.iss == configuration.issuer.absoluteString, !claims.sub.isEmpty,
              claims.aud.contains(clientID), claims.aud.count == 1 || claims.azp == clientID,
              claims.azp == nil || claims.azp == clientID,
              claims.exp > instant, claims.iat <= instant + 60, claims.iat < claims.exp,
              claims.nbf.map({ $0 <= instant + 60 }) ?? true, claims.nonce == nonce else {
            throw NativeAuthError.invalidIdentity
        }
        if let hash = claims.atHash,
           Data(SHA256.hash(data: Data(accessToken.utf8)).prefix(16)).base64URL != hash {
            throw NativeAuthError.invalidIdentity
        }
        return claims.sub
    }

    private static func rsaKey(modulus: Data, exponent: Data) -> SecKey? {
        guard (256...1024).contains(modulus.count), (1...8).contains(exponent.count) else { return nil }
        // SecKey accepts the PKCS#1 sequence of two unsigned JWK integers.
        func der(_ tag: UInt8, _ body: Data) -> Data {
            let count = body.count
            let length = count < 128 ? [UInt8(count)] : count < 256
                ? [0x81, UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 255)]
            return Data([tag] + length) + body
        }
        func integer(_ value: Data) -> Data {
            der(0x02, value.first! >= 128 ? Data([0]) + value : value)
        }
        let encoded = der(0x30, integer(modulus) + integer(exponent))
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let key = SecKeyCreateWithData(encoded as CFData, attributes, nil), SecKeyGetBlockSize(key) >= 256
        else { return nil }
        return key
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL value: String) {
        guard !value.isEmpty, value.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        let standard = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: standard + String(repeating: "=", count: (4 - standard.count % 4) % 4))
    }
}
