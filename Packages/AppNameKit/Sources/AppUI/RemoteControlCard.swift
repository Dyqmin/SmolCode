import AppCore
import CoreImage.CIFilterBuiltins
import Runners
import SwiftUI

/// Remote Control for the selected Session (ADR 0064): its state, the claude.ai link and a QR code for the
/// phone. Shown under the Session card while it's on.
struct RemoteControlCard: View {
    @Environment(AppModel.self) private var model
    let id: SessionID
    @State private var showQR = false

    var body: some View {
        let link = model.remoteLinks[id]
        Card(title: "Remote Control") {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text(status).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Circle().fill(color).frame(width: 7, height: 7).frame(width: 16)
                }
                if let link {
                    HStack(spacing: 6) {
                        Button("Open") { NSWorkspace.shared.open(link) }.buttonStyle(.wash)
                        Button("Copy Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link.absoluteString, forType: .string)
                        }
                        .buttonStyle(.wash)
                        Button { showQR.toggle() } label: { Image(systemName: "qrcode") }
                            .buttonStyle(.wash)
                            .help("Show a QR code for the Claude app on your phone")
                            .popover(isPresented: $showQR, arrowEdge: .leading) { QRCodeView(url: link).padding(16) }
                    }
                }
                Button("Turn Off") { Task { await model.setRemoteControl(false, for: id) } }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.cardLabel)
            }
        }
    }

    private var bridge: BridgeState? { model.runtime(for: id)?.bridge }

    private var status: String {
        if model.terminal(for: id)?.isProcessRunning == true { return "On in the terminal (it shows its own link)" }
        guard model.runtime(for: id)?.runner.isProcessRunning == true else { return "Starting…" }
        switch bridge?.state {
        case "ready"?, "connected"?: return "On: continue here, on claude.ai or in the Claude app"
        case "failed"?: return "Disconnected" + (bridge?.detail.map { ": \($0)" } ?? "")
        case let other?: return other.prefix(1).uppercased() + other.dropFirst() + "…"
        case nil: return model.remoteLinks[id] == nil ? "Connecting…" : "On"
        }
    }

    private var color: Color {
        switch bridge?.state {
        case "ready"?, "connected"?: .green
        case "failed"?: .red
        default: model.terminal(for: id)?.isProcessRunning == true ? .green : .orange
        }
    }
}

/// A QR code of the link, drawn crisp at any size.
struct QRCodeView: View {
    let url: URL

    var body: some View {
        VStack(spacing: 10) {
            if let image = Self.image(url.absoluteString) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: 180, height: 180)
                    .padding(10).background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Text("Scan with your phone's camera").font(.caption).foregroundStyle(.secondary)
        }
    }

    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
