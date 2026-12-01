import SwiftUI

struct InstallProgressView: View {
    let app: AppInfoPresentable
    let status: LocalizedStringKey
    let detail: LocalizedStringKey?
    let progress: Double?
    let tint: Color
    let showsActivity: Bool
    let onClose: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                FRAppIconView(app: app, size: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name ?? "Unnamed IPA")
                        .font(.headline)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(tint)
                }
                Spacer(minLength: 0)
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .background {
                                Circle().fill(.quaternary).frame(width: 28, height: 28)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
            }

            if let progress, progress.isFinite {
                let value = min(max(progress, 0), 1)
                HStack(spacing: 10) {
                    ProgressView(value: value)
                        .tint(value == 1 ? .green : .accentColor)
                    Text("\(Int(value * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(status)
                .accessibilityValue("\(Int(value * 100))%")
            } else if showsActivity {
                ProgressView()
                    .progressViewStyle(.linear)
                    .accessibilityLabel(status)
            }

            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
