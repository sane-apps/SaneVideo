import SwiftUI

/// Identifies the local editing workflow; optional cloud services are separate.
struct PrivacyBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: Theme.Typography.iconSizeXS))
                .foregroundColor(.green)

            Text("Local Processing")
                .font(.system(size: Theme.Typography.fontSizeXS, weight: .medium))
                .foregroundStyle(Theme.Colors.textPrimary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.green.opacity(0.15))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.green.opacity(0.5), lineWidth: 1)
        )
    }
}

/// Compact privacy indicator for settings
struct CompactPrivacyBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: Theme.Typography.iconSizeXS))
                .foregroundColor(.green)
            Text("Local Processing")
                .saneReadableSupportText()
        }
    }
}
