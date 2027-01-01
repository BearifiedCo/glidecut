import AuthenticationServices
import Foundation

struct AccountSession: Equatable {
    var accountID: UUID
    var email: String?
}

@MainActor
final class AccountClient {
    private(set) var session: AccountSession?
    private(set) var lastError: String?

    func restoreCachedSession() {
        guard let raw = KeychainStore.get(.accountID), let id = UUID(uuidString: raw) else {
            session = nil
            return
        }
        session = AccountSession(accountID: id, email: nil)
    }

    func signInWithApple(credential: ASAuthorizationAppleIDCredential) async {
        guard ChinaPrivacy.allowsAccountNetwork else {
            lastError = ChinaPrivacy.blockedMessage
            return
        }
        guard let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }) else {
            lastError = "Sign in with Apple did not return an identity token."
            return
        }
        await post(path: "/v1/auth/apple", body: [
            "identityToken": token,
            "appleUser": credential.user
        ])
    }

    func requestMagicLink(email: String) async -> Bool {
        guard ChinaPrivacy.allowsAccountNetwork else {
            lastError = ChinaPrivacy.blockedMessage
            return false
        }
        _ = await post(path: "/v1/auth/magic/start", body: ["email": email], storeSession: false)
        lastError = nil
        return true
    }

    func completeMagicLink(token: String) async {
        guard ChinaPrivacy.allowsAccountNetwork else {
            lastError = ChinaPrivacy.blockedMessage
            return
        }
        await post(path: "/v1/auth/magic/complete", body: ["token": token])
    }

    func refreshEntitlement() async -> String? {
        guard ChinaPrivacy.allowsAccountNetwork else { return KeychainStore.get(.entitlementToken) }
        guard let refresh = KeychainStore.get(.refreshToken) else { return KeychainStore.get(.entitlementToken) }
        do {
            let json = try await send(path: "/v1/entitlements/refresh", body: ["refreshToken": refresh])
            if let nextRefresh = json["refreshToken"] as? String {
                KeychainStore.set(nextRefresh, for: .refreshToken)
            }
            if let access = json["accessToken"] as? String {
                KeychainStore.set(access, for: .accessToken)
            }
            if let entitlement = json["entitlement"] as? String {
                KeychainStore.set(entitlement, for: .entitlementToken)
                return entitlement
            }
        } catch {
            return KeychainStore.get(.entitlementToken)
        }
        return KeychainStore.get(.entitlementToken)
    }

    func attachStoreKitTransaction(_ jws: String) async {
        guard session != nil else { return }
        _ = try? await send(path: "/v1/purchases/apple", body: ["signedTransaction": jws])
        _ = await refreshEntitlement()
    }

    func claimLegacyGrant() async {
        guard session != nil, BuildChannel.current.isMacAppStore else { return }
        guard let jws = await LegacyGrant.signedMacAppStoreTransaction() else { return }
        _ = try? await send(path: "/v1/legacy/claim", body: ["signedAppTransaction": jws])
        _ = await refreshEntitlement()
    }

    func deleteAccount() async -> Bool {
        do {
            _ = try await send(path: "/v1/account/delete", body: [:])
            await signOutRemote()
            signOut(clearLegacy: false)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func signOutRemote() async {
        _ = try? await send(path: "/v1/auth/sign-out", body: [:])
    }

    func signOut(clearLegacy: Bool) {
        session = nil
        KeychainStore.clearAccountSecrets()
        if clearLegacy { KeychainStore.delete(.legacyGrant) }
    }

    @discardableResult
    private func post(path: String, body: [String: String], storeSession: Bool = true) async -> [String: Any]? {
        do {
            let json = try await send(path: path, body: body)
            if storeSession { apply(json) }
            lastError = nil
            return json
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    private func apply(_ json: [String: Any]) {
        guard let raw = json["accountID"] as? String, let id = UUID(uuidString: raw) else { return }
        session = AccountSession(accountID: id, email: json["email"] as? String)
        KeychainStore.set(id.uuidString, for: .accountID)
        if let refresh = json["refreshToken"] as? String {
            KeychainStore.set(refresh, for: .refreshToken)
        }
        if let access = json["accessToken"] as? String {
            KeychainStore.set(access, for: .accessToken)
        }
        if let entitlement = json["entitlement"] as? String {
            KeychainStore.set(entitlement, for: .entitlementToken)
        }
    }

    private func send(path: String, body: [String: String]) async throws -> [String: Any] {
        var components = URLComponents()
        components.scheme = "https"
        components.host = MonetizationConfig.accountAPIHost
        components.path = path
        guard let url = components.url else { throw AccountClientError.unavailable }
        _ = try NetworkAllowlist.validated(url)
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        if let access = KeychainStore.get(.accessToken) {
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        }
        return try await send(request, retried: false)
    }

    private func send(_ request: URLRequest, retried: Bool) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountClientError.unavailable }
        if http.statusCode == 401 {
            if !retried, request.url?.path != "/v1/entitlements/refresh" {
                _ = await refreshEntitlement()
                var retry = request
                if let access = KeychainStore.get(.accessToken) {
                    retry.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
                }
                return try await send(retry, retried: true)
            }
            signOut(clearLegacy: false)
            throw AccountClientError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else { throw AccountClientError.unavailable }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
