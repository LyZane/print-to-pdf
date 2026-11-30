import SwiftUI

struct MembershipStatusView: View {
    @ObservedObject var purchases: PurchaseManager
    @ObservedObject var quota: UsageQuota
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: quota.isUnlimited ? "checkmark.seal.fill" : "crown.fill")
                .foregroundStyle(quota.isUnlimited ? Color.green : Color.orange)
            Text(quota.isUnlimited
                ? L10n.string("membership.unlimited")
                : L10n.format("membership.remaining", quota.remaining))
                .font(.footnote)
            Spacer()
            if !quota.isUnlimited {
                Button(L10n.string("membership.upgrade"), action: action)
            }
        }
    }
}

struct MembershipSettingsView: View {
    @ObservedObject var purchases: PurchaseManager
    @ObservedObject var quota: UsageQuota

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Label(L10n.string("membership.title"), systemImage: "crown.fill")
                    .font(.headline)
                HStack(spacing: 8) {
                    Image(systemName: quota.isUnlimited ? "checkmark.seal.fill" : "crown.fill")
                        .foregroundStyle(quota.isUnlimited ? Color.green : Color.orange)
                    Text(quota.isUnlimited
                        ? L10n.string("membership.unlimited")
                        : L10n.format("membership.remaining", quota.remaining))
                }
                if quota.isUnlimited {
                    Text(L10n.string(purchases.hasLifetime ? "membership.lifetime_active" : "membership.yearly_active"))
                        .foregroundStyle(.secondary)
                } else {
                    Text(L10n.string("membership.free_description"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    MembershipOptionsView(purchases: purchases)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }
}

struct MembershipSheetView: View {
    @ObservedObject var purchases: PurchaseManager
    @ObservedObject var quota: UsageQuota
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.string(quota.remaining == 0 ? "membership.sheet_title" : "membership.title"))
                                .font(.title2.bold())
                            Text(L10n.string(quota.remaining == 0 ? "membership.title" : "membership.unlimited"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(L10n.string("membership.sheet_description"))
                        .fixedSize(horizontal: false, vertical: true)
                    if quota.isUnlimited {
                        Label(L10n.string("membership.purchase_success"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        MembershipOptionsView(purchases: purchases)
                    }
                    Text(L10n.string("membership.local_note"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
            }
            Divider()
            HStack {
                Spacer()
                Button(L10n.string(quota.isUnlimited ? "membership.done" : "membership.not_now")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 540, height: 560)
        .onAppear {
            if quota.isUnlimited {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) {
                    dismiss()
                }
            }
        }
    }
}

private struct MembershipOptionsView: View {
    @ObservedObject var purchases: PurchaseManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            purchaseButton(
                productID: PurchaseManager.yearlyProductID,
                title: L10n.string("membership.yearly"),
                note: L10n.string("membership.yearly_note"),
                price: L10n.format("membership.per_year", purchases.displayPrice(for: PurchaseManager.yearlyProductID))
            )
            purchaseButton(
                productID: PurchaseManager.lifetimeProductID,
                title: L10n.string("membership.lifetime"),
                note: L10n.string("membership.lifetime_note"),
                price: purchases.displayPrice(for: PurchaseManager.lifetimeProductID)
            )
            if purchases.isLoadingProducts {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("membership.loading"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if purchases.products.isEmpty {
                Button(L10n.string("membership.retry")) {
                    Task { await purchases.refreshProducts() }
                }
            }
            Button(L10n.string("membership.restore")) {
                Task { await purchases.restorePurchases() }
            }
            .disabled(purchases.isRestoring || purchases.purchasingProductID != nil)
            if purchases.isRestoring {
                ProgressView().controlSize(.small)
            }
            if let message = purchases.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func purchaseButton(productID: String, title: String, note: String, price: String) -> some View {
        Button {
            Task { await purchases.purchase(productID: productID) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if purchases.purchasingProductID == productID {
                    ProgressView().controlSize(.small)
                } else {
                    Text(price).font(.headline)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(purchases.product(for: productID) == nil || purchases.purchasingProductID != nil || purchases.isRestoring)
    }
}
