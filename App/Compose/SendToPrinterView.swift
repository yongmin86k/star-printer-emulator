import StarEmuCore
import SwiftUI

/// Popover that sends the open document to a real printer's raw port.
struct SendToPrinterView: View {
    private enum Status: Equatable {
        case idle
        case sending
        case sent(bytes: Int, to: String)
        case failed(PrintClient.SendError)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let document: ReceiptDocument
    @State private var status: Status = .idle
    @State private var sending: Task<Void, Never>?

    var body: some View {
        @Bindable var settings = model.settings
        let profile = settings.sendProfile
        // A raster-only printer gets an image whatever was chosen for the other model.
        let format = profile.commandSet.printsText ? settings.sendFormat : .image
        VStack(alignment: .leading, spacing: 12) {
            Text("Send to Printer").font(.headline)
            Form {
                TextField("Address", text: $settings.sendHost, prompt: Text("IP address or host name"))
                TextField("Port", value: $settings.sendPort, format: .number.grouping(.never))
                Picker("Printer", selection: $settings.sendModelID) {
                    ForEach(DeviceProfile.all) { Text($0.displayName).tag($0.id) }
                }
                Picker("Send as", selection: Binding(get: { format }, set: { settings.sendFormat = $0 })) {
                    Text("Text").tag(PrintFormat.text)
                    Text("Image").tag(PrintFormat.image)
                }
                .pickerStyle(.segmented)
                .disabled(!profile.commandSet.printsText)
            }
            Text(profile.commandSet.printsText
                ? "Sent as raw bytes to the printer's print port, the way this emulator receives jobs."
                : "\(profile.displayName) prints images only. Sent as raw bytes to the printer's print port.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            statusLine
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Send") { send(as: format) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(status == .sending || !model.canPrint(document) || settings.sendAddress.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 340)
        .onDisappear { sending?.cancel() }
    }

    @ViewBuilder private var statusLine: some View {
        switch status {
        case .idle:
            EmptyView()
        case .sending:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Sending…").foregroundStyle(.secondary)
            }
        case .sent(let bytes, let destination):
            Label("Sent \(Int64(bytes), format: .byteCount(style: .file)) to \(destination)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let error):
            VStack(alignment: .leading, spacing: 4) {
                Label(error.description, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                if case .connection = error {
                    Text("If the address is right, check that the printer is on and that this app is allowed under System Settings ▸ Privacy & Security ▸ Local Network.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func send(as format: PrintFormat) {
        let destination = "\(model.settings.sendAddress):\(model.settings.sendPort)"
        status = .sending
        sending = Task {
            do {
                status = .sent(bytes: try await model.send(document, as: format), to: destination)
            } catch let error as PrintClient.SendError {
                status = .failed(error)
            } catch is CancellationError {
                status = .idle
            } catch {
                status = .failed(.connection(error.localizedDescription))
            }
        }
    }
}
