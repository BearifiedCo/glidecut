import Foundation

enum NetworkAllowlist {
    static func allows(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), url.scheme?.lowercased() == "https" else { return false }
        return MonetizationConfig.allowedNetworkHosts.contains(host)
    }

    static func validated(_ url: URL) throws -> URL {
        guard allows(url) else { throw AccountClientError.hostNotAllowed }
        return url
    }
}

enum AccountClientError: LocalizedError {
    case hostNotAllowed
    case unavailable
    case cancelled
    case pending
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .hostNotAllowed: return "GlideCut blocked a network request to an unexpected host."
        case .unavailable: return "The account service is unavailable. Existing access stays in place."
        case .cancelled: return "The request was cancelled."
        case .pending: return "The request is still pending."
        case .unauthorized: return "Sign in again to refresh this account."
        }
    }
}
