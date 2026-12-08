import SwiftUI

struct InstallProgressView: View {
    let app: AppInfoPresentable
    let status: LocalizedStringKey
    let detail: String?
    let progress: Double?
    let tint: Color
    let statusIcon: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let showsActivity: Bool

    @ScaledMetric(relativeTo: .title2) private var iconSize: CGFloat = 48

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                FRAppIconView(app: app, size: min(iconSize, 72))
                    .accessibilityHidden(true)
                Text(app.name ?? "Unnamed app")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: statusIcon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(status)
                        .font(.subheadline.weight(.semibold))
                }
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let progress, progress.isFinite {
                    let value = min(max(progress, 0), 1)
                    HStack(spacing: 8) {
                        ProgressView(value: value).tint(tint)
                            .animation(reduceMotion ? nil : .linear(duration: 0.2), value: value)
                        Text(value, format: .percent.precision(.fractionLength(0)))
                            .font(.footnote.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(status)
                } else if showsActivity {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(.secondary)
                        .accessibilityLabel(status)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
        }
    }
}
