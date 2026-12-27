import SwiftUI

/// Settings screen for selecting or testing the Anisette v3 server used for Apple ID sign-in.
struct AnisetteView: View {
    @Bindable var store: AnisetteStore
    @State private var testing = false
    @State private var testMessage: String?
    @State private var testSucceeded = false

    var body: some View {
        Form {
            Section {
                ForEach(AnisetteStore.presets) { preset in
                    Button {
                        store.serverURL = preset.url
                        testMessage = nil
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name).foregroundStyle(.primary)
                                Text(preset.url).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if store.serverURL == preset.url {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                }
            } header: {
                Text("Presets")
            }

            Section {
                TextField("https://ani.sidestore.io", text: $store.serverURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.body.monospaced())

                Button {
                    Task { await testServer() }
                } label: {
                    HStack {
                        Label("Test & Provision Anisette v3", systemImage: "network")
                        if testing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(testing || store.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Reset Provisioning (adi.pb)", role: .destructive) {
                    store.resetProvisioning()
                    testSucceeded = true
                    testMessage = "Provisioning reset. Next sign-in will create a fresh adi.pb."
                }
            } header: {
                Text("Server URL")
            } footer: {
                if let testMessage {
                    Text(testMessage)
                        .foregroundStyle(testSucceeded ? Color.green : Color.red)
                } else {
                    Text("Anisette generates device authentication headers required by Apple ID sign-in. Your Apple ID password is never sent to the Anisette server.")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Anisette Server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }

    private func testServer() async {
        testing = true
        testMessage = nil
        defer { testing = false }
        do {
            let headers = try await AnisetteStore.fetchHeaders(from: store.serverURL)
            testSucceeded = true
            testMessage = "Connected (\(headers.count) headers received)."
        } catch {
            testSucceeded = false
            testMessage = error.localizedDescription
        }
    }
}
