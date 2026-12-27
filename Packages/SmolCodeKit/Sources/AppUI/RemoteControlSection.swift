import AppCore
import CoreImage.CIFilterBuiltins
import Runners
import SwiftUI

/// Remote Control in the Session card (ADR 0064): a switch, then while it's on its state, the claude.ai
/// link and a QR code for the phone.
struct RemoteControlSection: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model
    let id: SessionID
    @State private var showQR = false

    var body: some View {
        let on = model.remoteControl.wanted.contains(id)
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            Toggle(isOn: Binding(get: { on }, set: { new in Task { await model.remoteControl.set(new, for: id) } })) {
                Label {
                    Text("Remote Control")
                } icon: {
                    Image(systemName: "iphone.radiowaves.left.and.right").foregroundStyle(.textSecondary).frame(width: 16)
                }
                .font(.ui(size: theme.type.ui))
            }
            .toggleStyle(.switch).controlSize(.mini)
            .help("Continue this Session from claude.ai or the Claude app on your phone")
            if on {
                HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
                    Circle().fill(color).frame(width: 7, height: 7).frame(width: 16)
                    Text(status).font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let link = model.remoteControl.links[id] {
                    HStack(spacing: theme.spacing.s) {
                        Button("Open") { NSWorkspace.shared.open(link) }.buttonStyle(.wash)
                        Button("Copy Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link.absoluteString, forType: .string)
                        }
                        .buttonStyle(.wash)
                        Button { showQR.toggle() } label: { Image(systemName: "qrcode") }
                            .buttonStyle(.wash)
                            .help("Show a QR code for the Claude app on your phone")
                            .accessibilityLabel("QR code")
                            .popover(isPresented: $showQR, arrowEdge: .leading) { QRCodeView(url: link).padding(theme.spacing.ml) }
                    }
                    .padding(.leading, theme.spacing.xl)
                }
            }
        }
    }

    private var bridge: BridgeState? { model.runtime(for: id)?.bridge }

    private var status: String {
        if model.terminals[id]?.isProcessRunning == true { return "On in the terminal (it shows its own link)" }
        guard model.runtime(for: id)?.runner.isProcessRunning == true else { return "Starting…" }
        switch bridge?.state {
        case "ready"?, "connected"?: return "On: continue on claude.ai or in the Claude app"
        case "failed"?: return "Disconnected" + (bridge?.detail.map { ": \($0)" } ?? "")
        case let other?: return other.prefix(1).uppercased() + other.dropFirst() + "…"
        case nil: return model.remoteControl.links[id] == nil ? "Connecting…" : "On"
        }
    }

    private var color: Color {
        switch bridge?.state {
        case "ready"?, "connected"?: .green
        case "failed"?: .red
        default: model.terminals[id]?.isProcessRunning == true ? .green : .orange
        }
    }
}

/// A QR code of the link, drawn crisp at any size.
struct QRCodeView: View {
    @Environment(\.theme) private var theme
    let url: URL

    var body: some View {
        VStack(spacing: theme.spacing.m) {
            if let image = Self.image(url.absoluteString) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: 180, height: 180)
                    .padding(theme.spacing.m).background(Color.white, in: RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous))
            }
            Text("Scan with your phone's camera").font(.ui(.caption)).foregroundStyle(.textSecondary)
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
