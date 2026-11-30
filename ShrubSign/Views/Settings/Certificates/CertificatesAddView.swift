import SwiftUI
import NimbleViews
import UniformTypeIdentifiers

struct CertificatesAddView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var certificateURL: URL?
    @State private var profileURL: URL?
    @State private var password = ""
    @State private var nickname = ""
    @State private var picker: ImportFile?
    @State private var isSaving = false
    @State private var errorMessage: String?

    private enum ImportFile: String, Identifiable {
        case certificate, profile, package
        var id: Self { self }

        var type: UTType {
            switch self {
            case .certificate: return .p12
            case .profile: return .mobileProvision
            case .package: return .shrubSignCertificate
            }
        }
    }

    var body: some View {
        NBNavigationView("New Certificate", displayMode: .inline) {
            Form {
                Section {
                    Button("Import .shrubsign File", systemImage: "doc.badge.plus") { picker = .package }
                } footer: {
                    Text("A ShrubSign file includes the certificate, provisioning profile, and saved password.")
                }

                Section("Import separate files") {
                    Button {
                        picker = .certificate
                    } label: {
                        LabeledContent("Certificate", value: certificateURL?.lastPathComponent ?? "Choose P12")
                    }
                    Button {
                        picker = .profile
                    } label: {
                        LabeledContent("Provisioning profile", value: profileURL?.lastPathComponent ?? "Choose profile")
                    }
                    SecureField("Password, if required", text: $password)
                    TextField("Nickname (optional)", text: $nickname)
                }

                if isSaving { ProgressView("Importing certificate…") }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(isSaving || certificateURL == nil || profileURL == nil)
                }
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .sheet(item: $picker) { file in
                FileImporterRepresentableView(allowedContentTypes: [file.type]) { urls in
                    picker = nil
                    guard let url = urls.first else { return }
                    errorMessage = nil
                    switch file {
                    case .certificate: certificateURL = url
                    case .profile: profileURL = url
                    case .package:
                        isSaving = true
                        FR.importCertificateDocument(url, completion: finish)
                    }
                }
            }
        }
    }

    private func save() {
        guard let certificateURL, let profileURL, !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let suppliedPassword = password
        let suppliedName = nickname
        Task {
            let valid = await Task.detached(priority: .userInitiated) {
                FR.checkPasswordForCertificate(for: certificateURL, with: suppliedPassword, using: profileURL)
            }.value
            guard valid else {
                isSaving = false
                errorMessage = "Check the P12 password and the selected provisioning profile."
                return
            }
            FR.handleCertificateFiles(p12URL: certificateURL, provisionURL: profileURL,
                                      p12Password: suppliedPassword, certificateName: suppliedName, completion: finish)
        }
    }

    private func finish(_ error: Error?) {
        isSaving = false
        if let error { errorMessage = error.localizedDescription }
        else { dismiss() }
    }
}
