import SwiftUI
import UniformTypeIdentifiers

/// Signing setup as Settings rows, for setting up again after removing keys.
struct KeySetup: View {
    @Binding var keys: SigningKeys?
    let check: DeviceCheck
    var localDev: LocalDevVPN? = nil
    @State private var model = SetupModel()
    @State private var picking: PickingKind?
    @Environment(\.sharedFiles) private var sharedFiles

    private enum PickingKind: String, Identifiable {
        case p8, p12, profile
        var id: String { rawValue }

        var contentTypes: [UTType] {
            switch self {
            case .p8: [.kyosignP8]
            case .p12: [.pkcs12, .kyosignP12]
            case .profile: [.kyosignMobileProvision]
            }
        }
    }

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Method", selection: $model.mode) {
                    ForEach(SetupModel.Mode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            if model.mode == .imported {
            Section {
                Button { picking = .p12 } label: {
                    LabeledContent("Certificate (.p12)", value: model.p12Data == nil ? "Choose…" : model.p12Name)
                }

                SecureField("Password (optional)", text: $model.p12Password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button { picking = .profile } label: {
                    LabeledContent("Provisioning Profile", value: model.profileData == nil ? "Choose…" : model.profileName)
                }

                TextField("Custom Name (optional)", text: $model.certName)
            } header: {
                Text("Import Certificate")
            } footer: {
                Text("Import a .p12 certificate and matching .mobileprovision profile. Both stay in this iPhone's Keychain.")
            }

            Section {
                Button("Import & Save") {
                    if let ready = model.importCertificate() { keys = ready }
                }
                .disabled(!model.hasImportedCert)
            } footer: {
                if let error = model.error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).foregroundStyle(.red)
                        if let details = model.errorDetails {
                            DisclosureGroup("Apple Response") {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(details)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    Button("Copy Response", systemImage: "doc.on.doc") {
                                        UIPasteboard.general.string = details
                                    }
                                    .font(.caption)
                                }
                                .padding(.top, 4)
                            }
                            .font(.footnote)
                        }
                    }
                }
            }
        } else if model.mode == .appleID {
            Section {
                TextField("Apple ID (Email)", text: $model.appleEmail)
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                SecureField("Password", text: $model.applePassword)
                    .textContentType(.password)
                LabeledContent("Anisette", value: "On-Device (Local)")
            } header: {
                Text("Apple ID")
            } footer: {
                Text("Uses local on-device Anisette (no external servers). Supports trusted-device and SMS 2FA. Apps install automatically over LocalDevVPN.")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Section {
                if let localDev, localDev.hasRPPairing {
                    LabeledContent("This iPhone", value: model.udid.trimmed.isEmpty ? "Auto (LocalDevVPN)" : String(model.udid.trimmed.suffix(12)))
                } else {
                    TextField("UDID (optional)", text: $model.udid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(check.waiting ? "Waiting for iOS…" : "Get UDID from This iPhone", systemImage: "iphone.gen3") {
                        Task { await check.readUDID { model.udid = $0 } }
                    }
                }
            } header: {
                Text("This iPhone")
            } footer: {
                if let localDev, localDev.hasRPPairing {
                    Text("UDID is read automatically over LocalDevVPN — no profile install needed.")
                } else if let problem = check.error {
                    Text(problem).foregroundStyle(.red)
                } else {
                    Text("Pair in Settings → LocalDevVPN to read UDID automatically, or fetch it here.")
                }
            }

            Section {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    Task {
                        if let ready = await model.signInAppleID(localDev: localDev) {
                            keys = ready
                        }
                    }
                } label: {
                    HStack {
                        Text(model.appleStatus ?? "Sign In with Apple ID")
                        if model.busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(!model.hasAppleID || model.busy)
            } footer: {
                if let error = model.error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).foregroundStyle(.red)
                        if let details = model.errorDetails {
                            DisclosureGroup("Apple Response") {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(details)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    Button("Copy Response", systemImage: "doc.on.doc") {
                                        UIPasteboard.general.string = details
                                    }
                                    .font(.caption)
                                }
                                .padding(.top, 4)
                            }
                            .font(.footnote)
                        }
                    }
                }
            }
        } else {
            Section {
                TextField("Issuer ID", text: $model.issuer)
                TextField("Key ID", text: $model.keyID)
                Button { picking = .p8 } label: {
                    LabeledContent("Private Key (.p8)", value: model.p8.isEmpty ? "Choose…" : model.p8Name)
                }
                LinkRow(title: "Open App Store Connect API Keys", symbol: "safari", url: Links.apiKeys)
            } header: {
                Text("App Store Connect API Key")
            } footer: {
                Text("Needs a paid Apple Developer account. Make a Team Key with the Admin role and download its .p8 file.")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Section {
                TextField("UDID", text: $model.udid)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(check.waiting ? "Waiting for iOS…" : "Get UDID from This iPhone", systemImage: "iphone.gen3") {
                    Task { await check.readUDID { model.udid = $0 } }
                }
                Button("Choose from Your Account", systemImage: "person.crop.circle") { Task { await model.verify() } }
                    .disabled(!model.hasAPIKey || model.busy)
                ForEach(model.devices, id: \.udid) { device in
                    Button { model.udid = device.udid } label: {
                        LabeledContent(device.name) {
                            if model.udid == device.udid { Image(systemName: "checkmark") }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                Text("This iPhone")
            } footer: {
                if let problem = check.error {
                    Text(problem).foregroundStyle(.red)
                } else {
                    Text(check.waiting ? "Tap Allow, then open Settings → Profile Downloaded → Install, and come back here." : "Get UDID downloads a small profile for you to install in Settings. Trust the certificate first.")
                }
            }

            Section {
                Button {
                    Task { if let ready = await model.finish() { keys = ready } }
                } label: {
                    HStack {
                        Text("Set Up Signing")
                        if model.busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(!model.hasAPIKey || model.udid.trimmed.isEmpty || model.busy)
            } footer: {
                if let error = model.error {
                    Text(error).foregroundStyle(.red)
                    if error.hasPrefix("Apple already has") {
                        Link("Open Certificates", destination: Links.certificates)
                    }
                } else {
                    Text("Uses this iPhone's certificate, or creates one on your Apple account. The keys stay in the Keychain.")
                }
            }
        }
        }
        .onChange(of: sharedFiles) { picking = nil }
        .sheet(item: $picking) { kind in
            DocumentPicker(types: kind.contentTypes, onPick: { result in
                picking = nil
                switch kind {
                case .p8: model.readKey(result)
                case .p12: model.readP12(result)
                case .profile: model.readProfile(result)
                }
            }, onCancel: {
                picking = nil
            })
            .ignoresSafeArea()
        }
        .alert("Two-Factor Authentication", isPresented: $model.needsTwoFactor) {
            TextField("6-digit code", text: $model.twoFactorCode)
                .keyboardType(.numberPad)
            Button("Verify") { model.submitTwoFactorCode() }
            Button("Cancel", role: .cancel) { model.cancelTwoFactor() }
        } message: {
            Text("Enter the 6-digit verification code sent to your trusted Apple device or SMS.")
        }
        .confirmationDialog("Choose SMS Number", isPresented: $model.needsPhoneSelection, titleVisibility: .visible) {
            ForEach(model.phoneOptions) { phone in
                Button(phone.displayNumber) { model.selectPhone(phone) }
            }
            Button("Cancel", role: .cancel) { model.cancelPhoneSelection() }
        } message: {
            Text("Select the trusted phone number to receive the verification code.")
        }
    }
}
