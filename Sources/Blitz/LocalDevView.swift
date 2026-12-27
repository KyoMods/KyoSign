import SwiftUI

/// SideStore-style LocalDevVPN & On-Device Pairing Server screen.
struct LocalDevView: View {
    @Bindable var vpn: LocalDevVPN
    @State private var pickingPairing = false
    @State private var showAdvanced = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    statusIcon
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusTitle).font(.headline)
                        Text(statusSubtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await vpn.checkTunnel() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(vpn.status == .checking || vpn.testingTunnel)
                    .accessibilityLabel("Check Connection")
                }
                .padding(.vertical, 4)
            }

            Section {
                switch vpn.serverState {
                case .advertising:
                    HStack(spacing: 12) {
                        ProgressView()
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Advertising as KyoSign…").font(.headline)
                            Text("Open Settings → Developer → Remote Devices and tap KyoSign.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    Button("Stop Pairing Server", role: .destructive) {
                        vpn.stopPairingServer()
                    }
                case .pinReady(let pin):
                    VStack(spacing: 8) {
                        Text("Enter this code in Settings")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(pin)
                            .font(.system(size: 36, weight: .bold, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    Button("Cancel Pairing", role: .destructive) {
                        vpn.stopPairingServer()
                    }
                default:
                    if vpn.isPaired {
                        Label(vpn.status == .verified ? "Paired & Verified" : "Paired",
                              systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        if let label = vpn.activePairingLabel {
                            LabeledContent("File", value: label)
                        }
                        if vpn.hasRPPairing {
                            Button {
                                Task { await vpn.verifyRPPairingTunnel() }
                            } label: {
                                HStack {
                                    Text("Test RPPairing Tunnel")
                                    if vpn.testingTunnel { Spacer(); ProgressView() }
                                }
                            }
                            .disabled(vpn.testingTunnel)
                        }
                        Button("Pair Again (On-Device Server)", systemImage: "antenna.radiowaves.left.and.right") {
                            vpn.startPairingServer()
                        }
                        Button("Import Pairing File (.rppairing)") {
                            pickingPairing = true
                        }
                        Button("Remove Pairing", role: .destructive) {
                            vpn.removePairing()
                        }
                    } else {
                        Button("Start On-Device Pairing Server", systemImage: "antenna.radiowaves.left.and.right") {
                            vpn.startPairingServer()
                        }
                        Button("Import Pairing File (.rppairing)", systemImage: "doc.badge.plus") {
                            pickingPairing = true
                        }
                    }
                }
            } header: {
                Text("Pairing")
            } footer: {
                if case .failed(let message) = vpn.serverState {
                    Text(message).foregroundStyle(.red)
                } else if let error = vpn.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text("Start the on-device pairing server to advertise KyoSign on this iPhone (like SideStore), then open Settings → Developer / Remote Devices and enter the 6-digit code.")
                }
            }

            Section {
                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                    LabeledContent("Device IP") {
                        TextField(LocalDevVPN.defaultHost, text: $vpn.host)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("Lockdownd Port") {
                        TextField(String(LocalDevVPN.defaultPort), text: $vpn.port)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    LabeledContent("RPPairing Port") {
                        TextField(vpn.lastResolvedRPPort.map(String.init) ?? "Auto (49152)", text: $vpn.rpPortOverride)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    Button("Reset Defaults") {
                        vpn.resetDefaults()
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("LocalDevVPN")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
        .task { await vpn.checkTunnel() }
        .sheet(isPresented: $pickingPairing) {
            DocumentPicker(types: [.item], onPick: { result in
                pickingPairing = false
                vpn.importPairing(result)
            }, onCancel: {
                pickingPairing = false
            })
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch vpn.status {
        case .checking:
            ProgressView()
        case .connected, .verified:
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
        case .unreachable:
            Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.orange)
        case .unknown:
            Image(systemName: "circle.dashed").font(.title2).foregroundStyle(.secondary)
        }
    }

    private var statusTitle: String {
        switch vpn.status {
        case .unknown, .checking: "Checking…"
        case .verified: "LocalDevVPN Verified"
        case .connected: "LocalDevVPN Connected"
        case .unreachable: "LocalDevVPN Off"
        }
    }

    private var statusSubtitle: String {
        switch vpn.status {
        case .verified: "RPPairing tunnel ready"
        case .connected: vpn.hasRPPairing ? "Ready for installs" : "Start pairing server or import file"
        case .unreachable(let reason): reason
        default: "Looking for tunnel…"
        }
    }
}
