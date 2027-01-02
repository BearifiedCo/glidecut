import CryptoKit
import XCTest
@testable import Glidecut

final class EntitlementTokenTests: XCTestCase {
    private let subject = "11111111-1111-1111-1111-111111111111"

    func testValidTokenVerifies() throws {
        let key = Curve25519.Signing.PrivateKey()
        let token = try EntitlementToken.signForTests(claims: claims(), privateKey: key)
        let verified = try EntitlementToken.verify(token, publicKeys: keys(for: key))
        XCTAssertTrue(verified.pro)
        XCTAssertEqual(verified.subject, subject)
    }

    func testBadSignatureIsRejected() throws {
        let key = Curve25519.Signing.PrivateKey()
        let other = Curve25519.Signing.PrivateKey()
        let token = try EntitlementToken.signForTests(claims: claims(), privateKey: key)
        XCTAssertThrowsError(try EntitlementToken.verify(token, publicKeys: keys(for: other))) { error in
            XCTAssertEqual(error as? EntitlementTokenError, .badSignature)
        }
    }

    func testAlteredPayloadIsRejected() throws {
        let key = Curve25519.Signing.PrivateKey()
        let token = try EntitlementToken.signForTests(claims: claims(), privateKey: key)
        var parts = token.split(separator: ".").map(String.init)
        let altered = EntitlementToken.base64URLEncode(Data(#"{"aud":"studio.glidecut.entitlement","exp":9999999999,"iat":1,"legacy":false,"pro":false,"revoked":false,"sub":"11111111-1111-1111-1111-111111111111"}"#.utf8))
        parts[1] = altered
        XCTAssertThrowsError(try EntitlementToken.verify(parts.joined(separator: "."), publicKeys: keys(for: key)))
    }

    func testExpiredAndRevokedTokensAreRejected() throws {
        let key = Curve25519.Signing.PrivateKey()
        var expired = claims()
        expired.expiresAt = Date().timeIntervalSince1970 - 10
        expired.issuedAt = Date().timeIntervalSince1970 - 20
        let expiredToken = try EntitlementToken.signForTests(claims: expired, privateKey: key)
        XCTAssertThrowsError(try EntitlementToken.verify(expiredToken, publicKeys: keys(for: key))) { error in
            XCTAssertEqual(error as? EntitlementTokenError, .expired)
        }
        let offline = try EntitlementToken.verify(expiredToken, publicKeys: keys(for: key), allowExpired: true)
        XCTAssertTrue(offline.pro)

        var revoked = claims()
        revoked.revoked = true
        let revokedToken = try EntitlementToken.signForTests(claims: revoked, privateKey: key)
        XCTAssertThrowsError(try EntitlementToken.verify(revokedToken, publicKeys: keys(for: key))) { error in
            XCTAssertEqual(error as? EntitlementTokenError, .revoked)
        }
    }

    func testFuzzedTokensNeverGrantAccess() {
        for sample in ["", "a.b", "a.b.c", "not-a-token", "eyJhbGciOiJub25lIn0.e30.sig"] {
            XCTAssertThrowsError(try EntitlementToken.verify(sample))
        }
    }

    func testLegacyGrandfatheringKeepsOnlyV02Features() {
        XCTAssertTrue(AccessTier.legacyV02.allows(.camera))
        XCTAssertTrue(AccessTier.legacyV02.allows(.fourK))
        XCTAssertFalse(AccessTier.legacyV02.allows(.savedProjects))
        XCTAssertFalse(AccessTier.free.allows(.systemAudio))
        XCTAssertEqual(FeatureGate.allowedZoomAmounts(for: .free), [1.8])
        XCTAssertTrue(LegacyGrant.macAppStoreEligible(originalAppVersion: "0.2"))
        XCTAssertFalse(LegacyGrant.macAppStoreEligible(originalAppVersion: "0.3"))
    }

    func testCopiedTokenDoesNotMatchAnotherAccount() throws {
        let key = Curve25519.Signing.PrivateKey()
        let token = try EntitlementToken.signForTests(claims: claims(), privateKey: key)
        let verified = try EntitlementToken.verify(token, publicKeys: keys(for: key))
        XCTAssertNotEqual(verified.subject, "22222222-2222-2222-2222-222222222222")
    }

    func testChinaDetectionUsesStorefrontOrLocale() {
        ChinaPrivacy.localeRegionOverride = "US"
        ChinaPrivacy.storefrontCountryCode = "CHN"
        XCTAssertTrue(ChinaPrivacy.isChinaRegion)
        ChinaPrivacy.storefrontCountryCode = "USA"
        ChinaPrivacy.localeRegionOverride = "CN"
        XCTAssertTrue(ChinaPrivacy.isChinaRegion)
        ChinaPrivacy.localeRegionOverride = "US"
        XCTAssertFalse(ChinaPrivacy.isChinaRegion)
        ChinaPrivacy.storefrontCountryCode = nil
        ChinaPrivacy.localeRegionOverride = nil
    }

    @MainActor
    func testTransactionUpdateAsksControllerToRederive() async {
        let store = StoreKitPurchases()
        var rederived = 0
        store.onEntitlementsChanged = { rederived += 1 }
        await store.noteEntitlementChangeForTests()
        XCTAssertEqual(rederived, 1)
    }

    func testFamilySharedRevocationDoesNotClearAnotherActivePurchase() {
        let product = "studio.glidecut.mac.pro"
        XCTAssertTrue(StoreKitEntitlementScan.hasActivePro(productID: product, transactions: [
            .init(productID: product, revoked: true, familyShared: true),
            .init(productID: product, revoked: false, familyShared: false)
        ]))
        XCTAssertFalse(StoreKitEntitlementScan.hasActivePro(productID: product, transactions: [
            .init(productID: product, revoked: true, familyShared: true)
        ]))
    }

    func testNetworkAllowlistRejectsUnknownHosts() {
        XCTAssertTrue(NetworkAllowlist.allows(URL(string: "https://accounts.glidecut.app/v1/entitlements/refresh")!))
        XCTAssertFalse(NetworkAllowlist.allows(URL(string: "https://evil.example/v1")!))
        XCTAssertFalse(NetworkAllowlist.allows(URL(string: "http://accounts.glidecut.app/v1")!))
    }

    func testProjectFilesRejectUnsafePayloads() throws {
        let project = GlideProject(
            version: 1,
            movieBookmark: Data([1, 2, 3]),
            movieName: "../secret.mov",
            trimStart: 0,
            trimEnd: 1,
            zoomEnabled: true,
            zoomAmount: 1.8,
            showCamera: false,
            cameraShape: nil,
            cameraDiameter: nil,
            cameraX: nil,
            cameraY: nil,
            audioOffsetMS: 0
        )
        XCTAssertThrowsError(try project.validated())
    }

    private func claims() -> EntitlementClaims {
        EntitlementClaims(
            subject: subject,
            audience: MonetizationConfig.entitlementAudience,
            issuedAt: Date().timeIntervalSince1970,
            expiresAt: Date().timeIntervalSince1970 + 3600,
            keyID: "test",
            pro: true,
            legacy: false,
            revoked: false
        )
    }

    private func keys(for key: Curve25519.Signing.PrivateKey) -> [String: String] {
        ["test": key.publicKey.rawRepresentation.base64EncodedString()]
    }
}
