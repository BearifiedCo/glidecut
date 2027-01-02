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
    private var refreshTask: Task<RefreshOutcome, Never>?

    private enum RefreshOutcome {
        case refreshed
        case unauthorized
        case network
    }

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
        var body = [
            "identityToken": token,
            "appleUser": credential.user
        ]
        if let code = credential.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) {
            body["authorizationCode"] = code
        }
        await post(path: "/v1/auth/apple", body: body)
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
        switch await refreshSession() {
        case .refreshed, .network:
            return KeychainStore.get(.entitlementToken)
        case .unauthorized:
            return nil
        }
    }

    private func refreshSession() async -> RefreshOutcome {
        if let refreshTask { return await refreshTask.value }
        let task = Task { await self.performRefresh() }
        refreshTask = task
        let outcome = await task.value
        refreshTask = nil
        return outcome
    }

    private func performRefresh() async -> RefreshOutcome {
        guard ChinaPrivacy.allowsAccountNetwork else { return .network }
        guard let refresh = KeychainStore.get(.refreshToken) else { return .unauthorized }
        do {
            let json = try await send(path: "/v1/entitlements/refresh", body: ["refreshToken": refresh], allowRefresh: false)
            if let nextRefresh = json["refreshToken"] as? String {
                KeychainStore.set(nextRefresh, for: .refreshToken)
            }
            if let access = json["accessToken"] as? String {
                KeychainStore.set(access, for: .accessToken)
            }
            if let entitlement = json["entitlement"] as? String {
                KeychainStore.set(entitlement, for: .entitlementToken)
            }
            return .refreshed
        } catch AccountClientError.unauthorized {
            signOut(clearLegacy: false)
            return .unauthorized
        } catch {
            return .network
        }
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
        guard let refresh = KeychainStore.get(.refreshToken) else { return }
        _ = try? await send(path: "/v1/auth/sign-out", body: ["refreshToken": refresh])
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

    private func send(path: String, body: [String: String], allowRefresh: Bool = true) async throws -> [String: Any] {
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
        return try await send(request, retried: false, allowRefresh: allowRefresh)
    }

    private func send(_ request: URLRequest, retried: Bool, allowRefresh: Bool) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AccountClientError.unavailable }
        if http.statusCode == 401 {
            if allowRefresh, !retried, request.url?.path != "/v1/entitlements/refresh" {
                switch await refreshSession() {
                case .network:
                    throw AccountClientError.unavailable
                case .unauthorized:
                    throw AccountClientError.unauthorized
                case .refreshed:
                    var retry = request
                    if let access = KeychainStore.get(.accessToken) {
                        retry.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
                    }
                    return try await send(retry, retried: true, allowRefresh: false)
                }
            }
            signOut(clearLegacy: false)
            throw AccountClientError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else { throw AccountClientError.unavailable }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
