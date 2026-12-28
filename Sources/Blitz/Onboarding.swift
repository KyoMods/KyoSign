import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The setup a fresh install walks through before anything else: one task per page, and each
/// page only lets you continue once its task has really worked.
struct Onboarding: View {
    let installer: Installer
    let check: DeviceCheck
    let iconManager: AppIconManager
    let done: (SigningKeys) -> Void

    private enum Step: Int, CaseIterable {
        case welcome, certificate, apiKey, device, finish
    }

    @State private var step = Step.welcome
    @State private var forward = true
    @State private var model = SetupModel()
    @State private var picking: PickingKind?
    @State private var showHelp = false
    @State private var downloaded = false
    @State private var finished: SigningKeys?
    /// The text field being typed in. While the keyboard is up, the header shrinks and the
    /// bottom button steps aside.
    @FocusState private var focus: Field?

    private enum Field { case issuer, keyID, udid, p12Password, certName, appleEmail, applePassword }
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

    private var showsButtons: Bool { focus == nil && (primaryEnabled || model.busy) }

    var body: some View {
        ScrollView {
            page
                .id(step)
                .transition(.asymmetric(
                    insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                    removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        // Bars that content fades under, instead of blocks that cut it off.
        .safeAreaBar(edge: .top) { topBar }
        .safeAreaBar(edge: .bottom) {
            if showsButtons {
                bottomBar.transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .animation(.smooth(duration: 0.3), value: showsButtons)
        .animation(.smooth(duration: 0.3), value: focus == nil)
        .tint(.indigo)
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
        .checksTrust(check)
        .sensoryFeedback(.success, trigger: check.trusted) { _, new in new == true }
        .sensoryFeedback(.selection, trigger: step)
    }

    // MARK: Frame

    private var topBar: some View {
        HStack {
            Button {
                go(to: Step(rawValue: step.rawValue - 1) ?? .welcome)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .opacity(step == .welcome || finished != nil ? 0 : 1)
            .disabled(step == .welcome || finished != nil || model.busy)
            .accessibilityLabel("Back")

            Spacer()
            // A dot per step after the welcome page.
            HStack(spacing: 6) {
                ForEach(Step.allCases.dropFirst(), id: \.self) { item in
                    Capsule()
                        .fill(item.rawValue <= step.rawValue ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                        .frame(width: item == step ? 22 : 8, height: 8)
                }
            }
            .opacity(step == .welcome ? 0 : 1)
            .animation(.snappy, value: step)
            .accessibilityElement()
            .accessibilityLabel("Step \(step.rawValue) of \(Step.allCases.count - 1)")
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            Button(action: primaryAction) {
                HStack(spacing: 8) {
                    if model.busy { ProgressView().tint(.white) }
                    Text(primaryTitle)
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!primaryEnabled || model.busy)

            if canDownloadAgain {
                Button("Download Again", action: installer.downloadCertificate)
                    .font(.subheadline.weight(.medium))
                    .disabled(model.busy)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: 520)
        .animation(.snappy, value: primaryTitle)
    }

    private func go(to next: Step) {
        focus = nil
        forward = next.rawValue > step.rawValue
        model.error = nil
        withAnimation(.smooth(duration: 0.35)) { step = next }
    }

    // MARK: Pages

    @ViewBuilder private var page: some View {
        switch step {
        case .welcome: welcome
        case .certificate: certificate
        case .apiKey: apiKey
        case .device: device
        case .finish: finish
        }
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            KyoSignIconThumbnail(
                icon: iconManager.selected,
                image: iconManager.image(for: iconManager.selected),
                size: 80
            )
            .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
            .padding(.top, 12)

            VStack(spacing: 6) {
                Text("KyoSign").font(.title.weight(.semibold))
                Text("Sign and refresh IPAs directly on this iPhone")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                feature("bolt", .secondary, "On-device signing", "Signs IPAs on this iPhone without a computer")
                feature("cable.connector", .secondary, "Flexible install", "Supports .p12 profiles, free Apple IDs over LocalDevVPN, and API keys")
                feature("lock", .secondary, "Local storage", "Keys and sessions stay in this iPhone's Keychain")
                feature("magnifyingglass", .secondary, "Sources", "Browse AltStore and Feather app feeds")
            }
            .padding(.top, 8)
        }
    }

    private var certificate: some View {
        VStack(spacing: 16) {
            header("checkmark.shield.fill", check.trusted == true ? .green : .indigo,
                   "Install Certificate",
                   "iOS only installs apps from servers it trusts. KyoSign makes its own certificate for this iPhone.")

            card {
                numbered(1, "Download", "Tap Download below, then Allow.", done: downloaded || check.trusted == true)
                Divider().padding(.leading, 44)
                numbered(2, "Install", "Settings → Profile Downloaded → Install.", done: check.trusted == true)
                Divider().padding(.leading, 44)
                numbered(3, "Trust", "Settings → General → About → Certificate Trust Settings → turn on KyoSign Install CA.",
                         done: check.trusted == true)
            }

            statusPill
        }
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            if check.checking && check.trusted != true {
                ProgressView().controlSize(.small)
                Text("Checking…")
            } else if check.trusted == true {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Trusted")
            } else {
                Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                Text(downloaded ? "Come back once it's trusted" : "Not trusted yet")
            }
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.fill.tertiary, in: .capsule)
        .contentTransition(.opacity)
        .animation(.smooth, value: check.trusted)
    }

    private var apiKey: some View {
        @Bindable var model = model
        return VStack(spacing: 16) {
            header("signature", .orange, "Set Up Signing",
                   model.mode == .imported
                   ? "Import your .p12 certificate and .mobileprovision profile to sign apps on this iPhone."
                   : model.mode == .appleID
                   ? "Sign in with a free or paid Apple ID using local on-device Anisette. Pair in Settings → LocalDevVPN to install."
                   : "KyoSign talks to Apple with an App Store Connect API key, to make profiles for the apps you install.")

            Picker("Method", selection: $model.mode) {
                ForEach(SetupModel.Mode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if model.mode == .imported {
                card {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Certificate (.p12)").font(.subheadline.weight(.medium))
                            Text(model.p12Data == nil ? "Your signing certificate" : model.p12Name)
                                .font(.footnote)
                                .foregroundStyle(model.p12Data == nil ? Color.secondary : Color.green)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(model.p12Data == nil ? "Choose" : "Change") { picking = .p12 }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    Divider().padding(.leading, 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Password").font(.subheadline.weight(.medium))
                        SecureField("Optional", text: $model.p12Password)
                            .font(.body.monospaced())
                            .focused($focus, equals: .p12Password)
                            .submitLabel(.next)
                            .onSubmit { focus = .certName }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    Divider().padding(.leading, 16)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Provisioning Profile").font(.subheadline.weight(.medium))
                            Text(model.profileData == nil ? "The .mobileprovision file" : model.profileName)
                                .font(.footnote)
                                .foregroundStyle(model.profileData == nil ? Color.secondary : Color.green)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(model.profileData == nil ? "Choose" : "Change") { picking = .profile }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    Divider().padding(.leading, 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Custom Name").font(.subheadline.weight(.medium))
                        TextField("Optional (e.g. My Cert)", text: $model.certName)
                            .focused($focus, equals: .certName)
                            .submitLabel(.done)
                            .onSubmit { focus = nil }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                errorText
            } else if model.mode == .appleID {
                card {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Apple ID").font(.subheadline.weight(.medium))
                        TextField("you@icloud.com", text: $model.appleEmail)
                            .keyboardType(.emailAddress)
                            .textContentType(.username)
                            .focused($focus, equals: .appleEmail)
                            .submitLabel(.next)
                            .onSubmit { focus = .applePassword }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    Divider().padding(.leading, 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Password").font(.subheadline.weight(.medium))
                        SecureField("Apple ID password", text: $model.applePassword)
                            .textContentType(.password)
                            .focused($focus, equals: .applePassword)
                            .submitLabel(.done)
                            .onSubmit { focus = nil }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                errorText
            } else {
                card {
                    field("Issuer ID", "e.g. 69a6de7e-…", text: $model.issuer, .issuer)
                    Divider().padding(.leading, 16)
                    field("Key ID", "e.g. 2X9R4HXF34", text: $model.keyID, .keyID)
                    Divider().padding(.leading, 16)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Private Key").font(.subheadline.weight(.medium))
                            Text(model.p8.isEmpty ? "The .p8 file you downloaded" : model.p8Name)
                                .font(.footnote)
                                .foregroundStyle(model.p8.isEmpty ? Color.secondary : Color.green)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(model.p8.isEmpty ? "Choose" : "Change") { picking = .p8 }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }

                errorText

                Button("How do I get a key?", systemImage: "questionmark.circle") { showHelp = true }
                    .font(.subheadline.weight(.medium))
                    .sheet(isPresented: $showHelp) { KeyHelp() }
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    private var device: some View {
        @Bindable var model = model
        return VStack(spacing: 16) {
            header("iphone.gen3", .blue, "This iPhone",
                   "Apple needs this iPhone's UDID to let apps run on it. iOS doesn't show it to apps, so pick one way below.")

            if !model.devices.isEmpty {
                card {
                    ForEach(Array(model.devices.enumerated()), id: \.element.udid) { index, item in
                        if index > 0 { Divider().padding(.leading, 56) }
                        Button { model.udid = item.udid } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "iphone")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(.body.weight(.medium))
                                    Text(item.udid).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: model.udid == item.udid ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(model.udid == item.udid ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text("Registered on your account").font(.footnote).foregroundStyle(.secondary)
            }

            card {
                Button {
                    Task { await check.readUDID { model.udid = $0 } }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "wand.and.sparkles").font(.title3).foregroundStyle(.tint).frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.waiting ? "Waiting for iOS…" : "Read It from This iPhone")
                                .font(.body.weight(.medium))
                            Text(check.waiting ? "Allow the profile, install it in Settings, then come back."
                                 : "Installs a small profile that only reports the UDID.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if check.waiting { ProgressView() }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 16)
                field("Or type it", "00000000-…", text: $model.udid, .udid)
            }

            if let problem = check.error {
                Text(problem).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            errorText
        }
        .textInputAutocapitalization(.characters)
        .autocorrectionDisabled()
    }

    private var finish: some View {
        VStack(spacing: 16) {
            if finished != nil {
                header("checkmark.circle.fill", .green, "You're All Set",
                       "Find apps in Discover, or pick an IPA in Install.")
                    .transition(.scale.combined(with: .opacity))
            } else {
                header("signature", .purple, "Create Your Certificate",
                       "KyoSign makes a signing key on this iPhone and asks Apple for a development certificate for it.")

                card {
                    summary("Certificate", check.trusted == true ? "Trusted" : "Not trusted", ok: check.trusted == true)
                    Divider().padding(.leading, 16)
                    summary("API Key", model.keyID.trimmed, ok: model.verified)
                    Divider().padding(.leading, 16)
                    summary("iPhone", String(model.udid.trimmed.suffix(12)), ok: model.hasUDID)
                }

                errorText
                if model.error?.hasPrefix("Apple already has") == true {
                    Link("Open Certificates", destination: Links.certificates).font(.subheadline.weight(.semibold))
                }
            }
        }
        .animation(.bouncy, value: finished != nil)
        .sensoryFeedback(.success, trigger: finished != nil)
    }

    // MARK: Actions

    private var primaryTitle: String {
        switch step {
        case .welcome: "Get Started"
        case .certificate:
            check.trusted == true ? "Continue" : downloaded ? "Check Again" : "Download Certificate"
        case .apiKey:
            if model.mode == .imported { "Import & Continue" }
            else if model.mode == .appleID { model.appleStatus ?? (model.busy ? "Signing In…" : "Sign In & Continue") }
            else { model.busy ? "Checking Key…" : "Continue" }
        case .device: "Continue"
        case .finish: finished != nil ? "Start Using KyoSign" : model.busy ? "Creating…" : "Create Certificate"
        }
    }

    private var primaryEnabled: Bool {
        switch step {
        case .welcome, .certificate, .finish: true
        case .apiKey:
            switch model.mode {
            case .imported: model.hasImportedCert
            case .appleID: model.hasAppleID
            case .apiKey: model.hasAPIKey
            }
        case .device: model.hasUDID
        }
    }

    private var canDownloadAgain: Bool { step == .certificate && downloaded && check.trusted != true }

    private func primaryAction() {
        switch step {
        case .welcome:
            go(to: .certificate)
        case .certificate:
            if check.trusted == true {
                go(to: .apiKey)
            } else if downloaded {
                Task { await check.checkTrust() }
            } else {
                downloaded = true
                installer.downloadCertificate()
            }
        case .apiKey:
            if model.mode == .imported {
                if let keys = model.importCertificate() {
                    finished = keys
                    go(to: .finish)
                }
            } else if model.mode == .appleID {
                Task {
                    if let keys = await model.signInAppleID() {
                        finished = keys
                        go(to: .finish)
                    }
                }
            } else {
                Task { if await model.verify() { go(to: .device) } }
            }
        case .device:
            go(to: .finish)
        case .finish:
            if let finished {
                done(finished)
            } else {
                Task {
                    if let keys = await model.finish() {
                        withAnimation { finished = keys }
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func header(_ symbol: String, _ color: Color, _ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            if focus == nil {
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(color)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 64, height: 64)
                    .background(color.opacity(0.14), in: .circle)
                    .transition(.scale.combined(with: .opacity))
            }
            Text(title).font(.title2.bold())
            if focus == nil {
                Text(text).font(.subheadline).foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
    }

    private func feature(_ symbol: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .background(.fill.quinary, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.separator.opacity(0.5)) }
    }

    private func numbered(_ number: Int, _ title: String, _ text: String, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(done ? AnyShapeStyle(Color.green) : AnyShapeStyle(.tint))
                if done {
                    Image(systemName: "checkmark").font(.caption.weight(.bold))
                } else {
                    Text("\(number)").font(.subheadline.weight(.bold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .animation(.smooth, value: done)
    }

    private func field(_ title: String, _ prompt: String, text: Binding<String>, _ which: Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.medium))
            TextField(prompt, text: text)
                .font(.body.monospaced())
                .focused($focus, equals: which)
                .submitLabel(which == .issuer ? .next : .done)
                .onSubmit { focus = which == .issuer ? .keyID : nil }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func summary(_ title: String, _ value: String, ok: Bool) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).font(.subheadline.monospaced()).lineLimit(1)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    @ViewBuilder private var errorText: some View {
        if let error = model.error {
            VStack(alignment: .leading, spacing: 8) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.leading)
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.red.opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
            .transition(.opacity)
        }
    }
}

/// Where to make an App Store Connect API key, and what to copy from there.
private struct KeyHelp: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section("Make the key") {
                    row("person.2", "Open Integrations", "In App Store Connect, go to Users and Access, then Integrations.")
                    row("plus.circle", "Add a Team Key", "Tap + under Team Keys, name it KyoSign and choose Admin access.")
                }
                Section("Copy into KyoSign") {
                    row("arrow.down.circle", "Download the .p8", "Apple lets you download it only once.")
                    row("number", "Copy both IDs", "The Issuer ID is above the list. The Key ID is beside your key.")
                }
            }
            .navigationTitle("Get an API Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    openURL(Links.apiKeys)
                } label: {
                    Label("Open App Store Connect API Keys", systemImage: "arrow.up.forward")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
            }
        }
        .tint(.indigo)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } icon: {
            Image(systemName: symbol)
        }
    }
}
