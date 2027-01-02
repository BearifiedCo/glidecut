import CryptoKit
import Foundation

struct EntitlementClaims: Equatable, Sendable {
    var subject: String
    var audience: String
    var issuedAt: TimeInterval
    var expiresAt: TimeInterval
    var keyID: String
    var pro: Bool
    var legacy: Bool
    var revoked: Bool
}

enum EntitlementTokenError: Error, Equatable {
    case malformed
    case unknownKey
    case badSignature
    case altered
    case expired
    case revoked
    case wrongAudience
}

enum EntitlementToken {
    static func verify(
        _ compact: String,
        publicKeys: [String: String] = MonetizationConfig.entitlementPublicKeys,
        now: Date = Date(),
        audience: String = MonetizationConfig.entitlementAudience,
        allowExpired: Bool = false
    ) throws -> EntitlementClaims {
        let parts = compact.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let headerData = base64URLDecode(parts[0]),
              let payloadData = base64URLDecode(parts[1]),
              let signature = base64URLDecode(parts[2]),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let payload = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        else { throw EntitlementTokenError.malformed }

        guard (header["alg"] as? String) == "EdDSA",
              let kid = header["kid"] as? String,
              let keyB64 = publicKeys[kid],
              let keyData = Data(base64Encoded: keyB64),
              keyData.count == 32
        else { throw EntitlementTokenError.unknownKey }

        let signingInput = Data((parts[0] + "." + parts[1]).utf8)
        let publicKey: Curve25519.Signing.PublicKey
        do {
            publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        } catch {
            throw EntitlementTokenError.unknownKey
        }
        guard publicKey.isValidSignature(signature, for: signingInput) else {
            throw EntitlementTokenError.badSignature
        }

        guard let subject = payload["sub"] as? String, UUID(uuidString: subject) != nil,
              let aud = payload["aud"] as? String,
              let iat = number(payload["iat"]),
              let exp = number(payload["exp"])
        else { throw EntitlementTokenError.altered }

        guard aud == audience else { throw EntitlementTokenError.wrongAudience }
        if payload["pro"] != nil && !(payload["pro"] is Bool) { throw EntitlementTokenError.altered }
        if payload["legacy"] != nil && !(payload["legacy"] is Bool) { throw EntitlementTokenError.altered }
        if payload["revoked"] != nil && !(payload["revoked"] is Bool) { throw EntitlementTokenError.altered }

        let claims = EntitlementClaims(
            subject: subject,
            audience: aud,
            issuedAt: iat,
            expiresAt: exp,
            keyID: kid,
            pro: payload["pro"] as? Bool ?? false,
            legacy: payload["legacy"] as? Bool ?? false,
            revoked: payload["revoked"] as? Bool ?? false
        )
        if claims.revoked { throw EntitlementTokenError.revoked }
        let nowStamp = now.timeIntervalSince1970
        if claims.issuedAt > nowStamp + 300 {
            throw EntitlementTokenError.expired
        }
        if !allowExpired {
            if claims.expiresAt <= nowStamp {
                throw EntitlementTokenError.expired
            }
            if nowStamp - claims.issuedAt > MonetizationConfig.tokenMaxAge {
                throw EntitlementTokenError.expired
            }
        }
        return claims
    }

    static func signForTests(
        claims: EntitlementClaims,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> String {
        let header: [String: Any] = ["alg": "EdDSA", "kid": claims.keyID, "typ": "JWT"]
        let payload: [String: Any] = [
            "sub": claims.subject,
            "aud": claims.audience,
            "iat": Int(claims.issuedAt),
            "exp": Int(claims.expiresAt),
            "pro": claims.pro,
            "legacy": claims.legacy,
            "revoked": claims.revoked
        ]
        let headerPart = base64URLEncode(try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]))
        let payloadPart = base64URLEncode(try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
        let signingInput = Data((headerPart + "." + payloadPart).utf8)
        let signature = try privateKey.signature(for: signingInput)
        return headerPart + "." + payloadPart + "." + base64URLEncode(signature)
    }

    private static func number(_ value: Any?) -> TimeInterval? {
        if let int = value as? Int { return TimeInterval(int) }
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ value: String) -> Data? {
        var padded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = padded.count % 4
        if remainder > 0 { padded.append(String(repeating: "=", count: 4 - remainder)) }
        return Data(base64Encoded: padded)
    }
}
