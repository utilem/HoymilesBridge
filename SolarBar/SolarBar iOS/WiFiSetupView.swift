import SwiftUI

/// Connects the inverter to the home Wi-Fi via its own access point.
struct WiFiSetupView: View {
    /// Called with the DTU's new address in the home network.
    var onFound: (String) -> Void

    @State private var model = WiFiSetupModel()
    @State private var ssid = ""
    @State private var password = ""
    @State private var accessPointPassword = ""

    var body: some View {
        Form {
            Section {
                Text("The iPhone briefly joins the inverter's own Wi-Fi, sends your Wi-Fi name and password, and then finds the inverter in your network. Stay close to the inverter while the sun is shining and keep the app open.")
            }

            Section {
                TextField("Wi-Fi name (SSID)", text: $ssid)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                PasswordField("Password", text: $password)
            } header: {
                Text("Your Wi-Fi")
            } footer: {
                Text("Most inverters only support 2.4 GHz networks.")
            }

            Section {
                PasswordField("Password (optional)", text: $accessPointPassword)
            } header: {
                Text("Inverter's Wi-Fi")
            } footer: {
                Text("Only needed if the inverter's Wi-Fi (name starting with DTU) asks for a password; see the label on the device.")
            }

            Section {
                Button {
                    Task {
                        await model.run(ssid: ssid.trimmingCharacters(in: .whitespaces),
                                        password: password,
                                        accessPointPassword: accessPointPassword)
                        if case .done(let host) = model.phase { onFound(host) }
                    }
                } label: {
                    Label("Connect Inverter", systemImage: "wifi")
                }
                .disabled(!canStart)
            }

            if model.phase != .idle {
                Section("Progress") {
                    progress
                }
            }
        }
        .navigationTitle("Wi-Fi Setup")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(model.phase.isRunning)
        .navigationBarBackButtonHidden(model.phase.isRunning)
    }

    private var canStart: Bool {
        !model.phase.isRunning
            && !ssid.trimmingCharacters(in: .whitespaces).isEmpty
            && ssid.utf8.count <= 32
            && (password.isEmpty || WiFiSetupModel.isValidPassphrase(password))
            && (accessPointPassword.isEmpty || WiFiSetupModel.isValidPassphrase(accessPointPassword))
    }

    @ViewBuilder
    private var progress: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .joiningAccessPoint:
            step("Joining the inverter's Wi-Fi …")
        case .readingConfiguration:
            step("Reading the inverter's settings …")
        case .sendingCredentials:
            step("Sending your Wi-Fi settings …")
        case .searchingHomeNetwork:
            step("Waiting for the inverter in your network (up to 2 minutes) …")
        case .done(let host):
            Label {
                Text("The inverter is connected at \(host). Enter this address in SolarBar's settings on the Mac and make it permanent in your router.")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .failed(let message):
            Label {
                Text(message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    private func step(_ title: LocalizedStringKey) -> some View {
        HStack {
            Text(title)
            Spacer()
            ProgressView()
        }
    }
}

/// A secure field with an eye button to check the input for typos; the DTU
/// cannot verify the password and drops off the network if it is wrong.
private struct PasswordField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    @State private var isRevealed = false

    init(_ title: LocalizedStringKey, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        HStack {
            Group {
                if isRevealed {
                    TextField(title, text: $text)
                } else {
                    SecureField(title, text: $text)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isRevealed ? Text("Hide password") : Text("Show password"))
        }
    }
}
