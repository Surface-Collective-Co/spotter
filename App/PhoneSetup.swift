import AppKit
import CoreImage.CIFilterBuiltins
import SpotterCore
import SwiftUI

/// Setup → Phone: turn the phone companion on, pair phones, remove them.
struct PhoneSetup: View {
    @Environment(AppModel.self) private var model
    @State private var enabled = false
    @State private var anywhere = false
    @State private var relayURL = ""
    @State private var port = CompanionConfig.defaultPort
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                Toggle("Let phones control Spotter", isOn: $enabled)
                    .onChange(of: enabled) { _, on in model.setCompanion(enabled: on, port: port) }
                if let problem = model.companionProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.onAir)
                }
            } header: { Text("Phone companion") } footer: {
                Text("A paired phone can see the cameras, change the service moment, put cameras on the screen, send cameras to saved shots, play moves and steer. This Mac keeps doing the work, so locking the phone changes nothing. Phones need the same network as this Mac unless “Use from anywhere” is on.")
            }

            if model.companion.enabled {
                Section {
                    Toggle("Use from anywhere", isOn: $anywhere)
                        .onChange(of: anywhere) { _, on in model.setAnywhere(on) }
                    if anywhere {
                        TextField("Relay address", text: $relayURL, prompt: Text("https://relay.example.org"))
                            .onSubmit { model.setRelayURL(relayURL) }
                        if relayURL.trimmingCharacters(in: .whitespaces) != model.companion.relayURL {
                            Button("Use this relay") { model.setRelayURL(relayURL) }
                        }
                    }
                    if anywhere, let status = model.relayStatus {
                        Label(status, systemImage: model.relayConnected ? "checkmark.circle.fill" : "clock")
                            .foregroundStyle(model.relayConnected ? Color.green : Palette.muted)
                    }
                } header: { Text("From anywhere") } footer: {
                    Text("Paired phones work on any network, not just church Wi-Fi, and Claude can connect. Spotter reaches out through a relay, a small server you run on the internet (see relay/README.md), so the church network needs no changes. Only paired phones and signed-in Claude accounts get in.")
                }

                Section("Pair a phone") {
                    if let code = model.pairingCode, let link = pairingLink(code.digits) {
                        HStack(alignment: .top, spacing: 20) {
                            QRCodeView(text: link).frame(width: 180, height: 180)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Point the phone's camera at this code and open the link.")
                                Text("Or open \(baseLink ?? "") on the phone and type:")
                                    .foregroundStyle(Palette.muted)
                                Text(code.digits.prefix(3) + " " + code.digits.suffix(3))
                                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                                    .textSelection(.enabled)
                                Text("The code works once, for 10 minutes.").font(.caption).foregroundStyle(Palette.muted)
                                Button("Cancel") { model.closePairing() }
                            }
                        }
                    } else {
                        if let name = model.justPaired {
                            Label("\(name) is paired.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        if baseLink == nil {
                            Text("This Mac isn't on a network, so no phone can reach it.").foregroundStyle(Palette.onAir)
                        }
                        Button("Pair a phone") { model.openPairing() }
                            .disabled(baseLink == nil)
                    }
                }

                Section("Paired phones") {
                    if model.companion.devices.isEmpty {
                        Text("No phones yet.").foregroundStyle(Palette.muted)
                    }
                    ForEach(model.companion.devices) { device in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(device.name)
                                Text("Paired \(device.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(Palette.muted)
                            }
                            Spacer()
                            Button("Remove", role: .destructive) { model.forgetDevice(device.id) }
                        }
                    }
                }

                Section {
                    if let url = model.claudeConnectorURL {
                        LabeledContent("Connector address") {
                            Text(url).textSelection(.enabled).font(.callout.monospaced())
                        }
                        Button("Copy address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url, forType: .string)
                        }
                        if let code = model.connectCode {
                            HStack {
                                Text("Connect code:")
                                Text(code.digits.prefix(3) + " " + code.digits.suffix(3))
                                    .font(.system(size: 26, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                                Spacer()
                                Button("Cancel") { model.closeConnectCode() }
                            }
                            Text("Type it on the page Claude opens. It works once, for 10 minutes.")
                                .font(.caption).foregroundStyle(Palette.muted)
                        } else {
                            Button("Get a connect code") { model.openConnectCode() }
                        }
                        ForEach(model.companion.claudeGrants) { grant in
                            HStack {
                                Text("Claude · connected \(grant.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                Spacer()
                                Button("Remove", role: .destructive) { model.forgetClaude(grant.id) }
                            }
                        }
                    } else {
                        Text("Turn on “Use from anywhere” to connect Claude.").foregroundStyle(Palette.muted)
                    }
                } header: { Text("Claude") } footer: {
                    Text("In Claude: Settings → Connectors → Add custom connector. Paste the connector address. When Claude asks you to sign in, type the connect code. Claude can then set up and change everything in Spotter (cameras, shots, moves, jobs, framing, the stage, the switcher, cues and settings) and run a service, and every change is saved here. It can only move cameras when none is live on the screen. Pairing phones and signing Claude in stay on this Mac.")
                }

                Section("Advanced") {
                    TextField("Port", value: $port, format: .number.grouping(.never))
                        .onSubmit { model.setCompanion(enabled: enabled, port: port) }
                    Text("Only change this if another app already uses port \(String(CompanionConfig.defaultPort)).")
                        .font(.caption).foregroundStyle(Palette.muted)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            guard !loaded else { return }
            enabled = model.companion.enabled
            anywhere = model.companion.anywhere
            relayURL = model.companion.relayURL
            port = model.companion.port
            loaded = true
        }
    }

    /// Through the relay when it's connected (works on any network), otherwise this Mac's own address.
    private var baseLink: String? {
        if model.relayConnected, let base = model.publicBase { return base + "/" }
        return LocalAddress.ipv4().first.map { "http://\($0):\(model.companion.port)/" }
    }

    private func pairingLink(_ digits: String) -> String? {
        baseLink.map { $0 + "#pair=" + digits }
    }
}

/// A crisp QR code for a link.
struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = Self.image(for: text) {
            Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
                .padding(8).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            Text(text).font(.caption.monospaced()).textSelection(.enabled)
        }
    }

    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
