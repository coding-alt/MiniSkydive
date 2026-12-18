import SwiftUI

/// Material 3 inspired supporting-text callout shared by every hint in the app.
/// Uses a tonal container, a leading icon and left-aligned multi-line text so
/// explanatory copy is easy to scan and never drifts to the trailing edge.
struct MSHintBanner: View {
    let text: String
    var icon: String = "info.circle.fill"
    var tint: Color = MSDesign.primary
    var compact: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 7 : 9) {
            Image(systemName: icon)
                .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: compact ? 14 : 16, height: compact ? 16 : 18)

            Text(text)
                .font(.system(size: compact ? 11 : 12, weight: .regular))
                .foregroundStyle(MSDesign.onSurfaceVariant)
                .lineSpacing(compact ? 1.5 : 2.5)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, compact ? 9 : 12)
        .padding(.vertical, compact ? 7 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(
                cornerRadius: compact ? MSDesign.cornerSmall : MSDesign.cornerMedium,
                style: .continuous
            )
            .fill(tint.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(
                cornerRadius: compact ? MSDesign.cornerSmall : MSDesign.cornerMedium,
                style: .continuous
            )
            .strokeBorder(tint.opacity(0.20), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}
