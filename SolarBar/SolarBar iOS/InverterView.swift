import HoymilesKit
import SwiftUI

/// Device information and network settings read directly from the DTU.
struct InverterView: View {
    @State private var model = InverterModel()
    @State private var addressDraft = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                addressSection
                if let error = model.errorMessage {
                    Section {
                        Label {
                            Text(error)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    }
                }
                if let information = model.information {
                    dtuSection(information)
                    inverterSections(information)
                }
                if let configuration = model.configuration {
                    networkSection(configuration)
                    cloudSection(configuration)
                }
                // setupSection is disabled until it is clear why SetConfig changed the
                // access point password of a DTU (see `set-wifi` in the CLI).
            }
            .navigationTitle("Inverter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable {
                await model.load()
                addressDraft = model.host
            }
            .task {
                addressDraft = model.host
                await model.load()
                addressDraft = model.host
            }
        }
    }

    private var addressSection: some View {
        Section {
            HStack {
                TextField("IP address", text: $addressDraft)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit {
                        Task { await model.setManualHost(addressDraft) }
                    }
                if model.isLoading || model.isScanning {
                    ProgressView()
                }
            }
            Button {
                Task {
                    await model.scan()
                    addressDraft = model.host
                }
            } label: {
                Label("Search Local Network", systemImage: "magnifyingglass")
            }
            .disabled(model.isScanning)
        } header: {
            Text("Address")
        } footer: {
            if let macHost = model.outdatedMacHost {
                Text("Found by searching the local network. SolarBar on the Mac still uses \(macHost); change it in SolarBar's settings.")
            } else {
                switch model.source {
                case .mac: Text("From SolarBar on the Mac.")
                case .scan: Text("Found by searching the local network.")
                case .manual: Text("Entered on this iPhone.")
                case nil: EmptyView()
                }
            }
        }
    }

    private var setupSection: some View {
        Section {
            NavigationLink {
                WiFiSetupView { host in
                    Task {
                        await model.adoptSetupResult(host: host)
                        addressDraft = model.host
                    }
                }
            } label: {
                Label("Connect to Wi-Fi…", systemImage: "wifi")
            }
        } footer: {
            Text("For a new inverter, or after changing your Wi-Fi.")
        }
    }

    private func dtuSection(_ information: DeviceInformation) -> some View {
        Section {
            LabeledContent("Serial number", value: information.dtuSerialNumber)
            LabeledContent("Firmware", value: information.dtu.softwareVersion)
            LabeledContent("Hardware", value: information.dtu.hardwareVersion)
        } header: {
            Text("DTU")
        } footer: {
            Text("The DTU (Data Transfer Unit) connects the inverter to the network. In the HMS-W models it is the built-in Wi-Fi module.")
        }
    }

    private func inverterSections(_ information: DeviceInformation) -> some View {
        ForEach(Array(information.inverters.enumerated()), id: \.element.serialNumber) { index, inverter in
            Section {
                LabeledContent("Serial number", value: inverter.serialNumberHex)
                LabeledContent("Firmware", value: inverter.softwareVersion)
                LabeledContent("Hardware", value: inverter.hardwareVersion)
            } header: {
                if information.inverters.count == 1 {
                    Text("Inverter")
                } else {
                    Text("Inverter \(index + 1)")
                }
            }
        }
    }

    private func networkSection(_ configuration: DTUConfiguration) -> some View {
        Section("Network") {
            LabeledContent("Mode") { Text(modeName(configuration.networkMode)) }
            LabeledContent("Wi-Fi", value: configuration.wifiSSID.isEmpty ? "–" : configuration.wifiSSID)
            // Unit undocumented: the HMS-W-2T reports positive values (not dBm).
            LabeledContent("Signal", value: configuration.wifiRSSI.formatted())
            LabeledContent("IP address", value: configuration.wifiIPAddress)
            LabeledContent("MAC address", value: configuration.wifiMACAddress)
            LabeledContent("Access point", value: configuration.accessPointSSID)
        }
    }

    private func cloudSection(_ configuration: DTUConfiguration) -> some View {
        Section {
            LabeledContent("Server", value: "\(configuration.serverDomainName):\(configuration.serverPort)")
            LabeledContent("Send interval", value: configuration.serverSendTime.formatted())
        } header: {
            Text("Hoymiles Cloud")
        } footer: {
            Text("SolarBar does not need the cloud; you may block the inverter's internet access in your router.")
        }
    }

    private func modeName(_ mode: NetworkMode?) -> LocalizedStringKey {
        switch mode {
        case .wifi: "Wi-Fi"
        case .sim: "Mobile network"
        case .lan: "Ethernet"
        case nil: "Unknown"
        }
    }
}
