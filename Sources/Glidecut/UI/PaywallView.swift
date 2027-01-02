import AppKit
import StoreKit
import SwiftUI

struct PaywallView: View {
    @Bindable var entitlements: EntitlementController
    let feature: ProFeature

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("GlideCut Pro").font(.title2.weight(.semibold))
            Text("\(feature.title) is part of Pro. Free recording and editing stay available.")
                .foregroundStyle(Color.glideMuted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(ProFeature.allCases, id: \.self) { item in
                    Label(item.title, systemImage: "checkmark")
                }
            }
            .font(.callout)
            Text(priceLine)
                .font(.headline)
            if entitlements.purchaseState == .pending {
                Text("This purchase is waiting for approval.")
                    .foregroundStyle(Color.glideMuted)
            } else if entitlements.purchaseState == .cancelled {
                Text("The purchase was cancelled. Your current edit is unchanged.")
                    .foregroundStyle(Color.glideMuted)
            } else if case .failed(let message) = entitlements.purchaseState {
                Text(message).foregroundStyle(.orange)
            }
            HStack {
                if BuildChannel.current.isMacAppStore {
                    Button("Buy") { Task { await entitlements.buy() } }
                        .buttonStyle(ActionStyle(fill: .glideMint))
                    Button("Restore Purchases") { Task { await entitlements.restore() } }
                }
                #if GLIDECUT_DIRECT
                Button("Buy on the web for $29") {
                    if let url = URL(string: "https://glidecut.app/#plans") {
                        NSWorkspace.shared.open(url)
                    }
                }
                #endif
                Button("Sign in to restore a purchase") { entitlements.showAccount = true }
                Spacer()
                Button("Not now") { entitlements.paywallFeature = nil }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private var priceLine: String {
        if BuildChannel.current.isMacAppStore {
            if let price = entitlements.store.product?.displayPrice {
                return "\(price) · One-time purchase"
            }
            return "One-time purchase"
        }
        #if GLIDECUT_DIRECT
        return "$29 on the web · One-time purchase"
        #else
        return "One-time purchase"
        #endif
    }
}
