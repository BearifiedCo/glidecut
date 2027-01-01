import AuthenticationServices
import SwiftUI

struct AccountSheet: View {
    @Bindable var entitlements: EntitlementController
    @State private var email = ""
    @State private var magicToken = ""
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("GlideCut account").font(.title2.weight(.semibold))
            Text("An account is optional. Free recording and editing work without signing in. An account lets one Pro purchase unlock both official apps.")
                .foregroundStyle(Color.glideMuted)
                .fixedSize(horizontal: false, vertical: true)
            if ChinaPrivacy.needsConsentScreen {
                ChinaConsentView(entitlements: entitlements)
            } else if entitlements.isSignedIn {
                Text("Signed in")
                Button("Sign out") { Task { await entitlements.signOut() } }
                Button("Delete Account", role: .destructive) { confirmDelete = true }
            } else {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = []
                } onCompletion: { result in
                    if case .success(let authorization) = result,
                       let credential = authorization.credential as? ASAuthorizationAppleIDCredential {
                        Task {
                            await entitlements.account.signInWithApple(credential: credential)
                            await entitlements.rederive()
                        }
                    }
                }
                .frame(height: 32)
                TextField("Email", text: $email)
                Button("Email me a sign-in link") {
                    Task { _ = await entitlements.account.requestMagicLink(email: email) }
                }
                Text("If that address can receive mail, a single-use link arrives within a few minutes. The link expires in 15 minutes.")
                    .font(.caption).foregroundStyle(Color.glideMuted)
                TextField("Paste the sign-in token", text: $magicToken)
                Button("Complete email sign-in") {
                    Task {
                        await entitlements.account.completeMagicLink(token: magicToken)
                        await entitlements.rederive()
                    }
                }
            }
            if let message = entitlements.account.lastError {
                Text(message).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Done") { entitlements.showAccount = false }
            }
        }
        .padding(24)
        .frame(width: 440)
        .alert("Delete this account?", isPresented: $confirmDelete) {
            Button("Delete Account", role: .destructive) {
                Task { _ = await entitlements.deleteAccount() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the GlideCut account, sessions and stored entitlement tokens. A Mac App Store purchase can still be restored with Restore Purchases. Apple may keep transaction records under its own legal obligations.")
        }
    }
}

struct ChinaConsentView: View {
    @Bindable var entitlements: EntitlementController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cross-border account processing").font(.headline)
            Text("If you create a GlideCut account from China, Bearified will transfer your email or Apple relay address, account ID and purchase records to processors outside mainland China, including the account service host, email provider, Apple and the web checkout provider. Recordings stay on this Mac. Free recording and editing do not require this consent.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Agree and continue") {
                    ChinaPrivacy.grantConsent()
                    entitlements.showChinaConsent = false
                }
                .buttonStyle(ActionStyle(fill: .glideMint))
                Button("Not now") {
                    entitlements.showChinaConsent = false
                    entitlements.showAccount = false
                }
            }
        }
    }
}
