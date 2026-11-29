import AppKit
import SwiftUI
import WebKit

/// A widget from the desktop app's `visualize` tool (ADR 0053), drawn in a sandboxed web view with our own
/// implementation of the host contract its guidelines document: the `c-{ramp}` / `t` / `ts` / `th` / `box` /
/// `node` / `arr` / `leader` classes, the CSS variables, `sendPrompt()` and `openLink()`. Scripts run;
/// network is limited to the guidelines' CDN allowlist by CSP; nothing persists.
struct VisualRow: View {
    let title: String
    let code: String
    /// Height the widget reported (HTML); SVG sizes from its viewBox instead.
    var reportedHeight: CGFloat?
    var onHeight: (CGFloat) -> Void = { _ in }
    var sendPrompt: (String) -> Void = { _ in }
    @Environment(\.transcriptMeasuring) private var measuring
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            Label("Made a visual", systemImage: "chart.xyaxis.line")
                .font(.system(size: theme.type.secondary)).foregroundStyle(.secondary)
                .help(title)
            Group {
                if measuring {
                    Color.clear  // the table measures rows off screen: no web view for that
                } else {
                    WidgetWebView(code: code, dark: theme.surface == .ink, onHeight: onHeight, sendPrompt: sendPrompt)
                }
            }
            .modifier(VisualSize(ratio: Self.svgRatio(code), height: reportedHeight))
            .accessibilityLabel(title)
        }
    }

    /// width / height from a leading `<svg … viewBox="0 0 W H">`; nil for HTML.
    static func svgRatio(_ code: String) -> CGFloat? {
        let head = code.prefix(400)
        guard head.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<svg"),
              let m = head.firstMatch(of: /viewBox="\s*[-\d.]+[\s,]+[-\d.]+[\s,]+([\d.]+)[\s,]+([\d.]+)\s*"/),
              let w = Double(m.1), let h = Double(m.2), w > 0, h > 0 else { return nil }
        return w / h
    }
}

private struct VisualSize: ViewModifier {
    let ratio: CGFloat?
    let height: CGFloat?
    func body(content: Content) -> some View {
        if let ratio {
            content.aspectRatio(ratio, contentMode: .fit).frame(maxWidth: .infinity)
        } else {
            content.frame(maxWidth: .infinity).frame(height: height ?? 240)
        }
    }
}

extension EnvironmentValues {
    /// True while the transcript measures a row's height off screen (heavy views draw a placeholder).
    @Entry var transcriptMeasuring = false
}

struct WidgetWebView: NSViewRepresentable {
    let code: String
    let dark: Bool
    let onHeight: (CGFloat) -> Void
    let sendPrompt: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(context.coordinator, name: "host")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")  // transparent: the transcript is the background
        web.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        context.coordinator.parent = self
        web.loadHTMLString(WidgetPage.html(for: code), baseURL: nil)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        web.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "host")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKUIDelegate {
        var parent: WidgetWebView?
        private var loaded = false

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "height":
                if let h = body["value"] as? Double, h > 0 { parent?.onHeight(CGFloat(min(h, 4000))) }
            case "sendPrompt":
                if let text = body["value"] as? String { parent?.sendPrompt(text) }
            case "openLink":
                if let s = body["value"] as? String, let url = URL(string: s) { Self.confirmOpen(url) }
            default:
                break
            }
        }

        /// Only the widget page itself loads; links go to the browser after a confirmation.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if !loaded, action.navigationType == .other, action.targetFrame?.isMainFrame == true {
                loaded = true
                decisionHandler(.allow)
                return
            }
            if action.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }  // iframes the page builds
            if action.navigationType == .linkActivated, let url = action.request.url { Self.confirmOpen(url) }
            decisionHandler(.cancel)
        }

        /// `window.open` / target=_blank: same confirmation, never a new web view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url { Self.confirmOpen(url) }
            return nil
        }

        static func confirmOpen(_ url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
            let alert = NSAlert()
            alert.messageText = "Open this link in your browser?"
            alert.informativeText = url.absoluteString
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
    }
}

/// The page around a widget: CSP, the host stylesheet and the host functions.
enum WidgetPage {
    static let allowedOrigins = ["https://cdnjs.cloudflare.com", "https://esm.sh", "https://cdn.jsdelivr.net",
                                 "https://unpkg.com", "https://fonts.googleapis.com", "https://fonts.gstatic.com"]

    static func html(for code: String) -> String {
        let o = allowedOrigins.joined(separator: " ")
        let csp = "default-src 'none'; script-src 'unsafe-inline' \(o); style-src 'unsafe-inline' \(o); "
            + "font-src data: \(o); img-src data: blob: \(o); connect-src \(o); media-src data: blob:"
        return """
            <!doctype html><html><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(csp)">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/@tabler/icons-webfont@3.19.0/dist/tabler-icons.min.css">
            <style>\(stylesheet)</style>
            <script>\(script)</script>
            </head><body>\(code)</body></html>
            """
    }

    /// The nine ramps of the guidelines (50, 100, 200, 400, 600, 800, 900).
    static let ramps: [(String, [String])] = [
        ("purple", ["#EEEDFE", "#CECBF6", "#AFA9EC", "#7F77DD", "#534AB7", "#3C3489", "#26215C"]),
        ("teal", ["#E1F5EE", "#9FE1CB", "#5DCAA5", "#1D9E75", "#0F6E56", "#085041", "#04342C"]),
        ("coral", ["#FAECE7", "#F5C4B3", "#F0997B", "#D85A30", "#993C1D", "#712B13", "#4A1B0C"]),
        ("pink", ["#FBEAF0", "#F4C0D1", "#ED93B1", "#D4537E", "#993556", "#72243E", "#4B1528"]),
        ("gray", ["#F1EFE8", "#D3D1C7", "#B4B2A9", "#888780", "#5F5E5A", "#444441", "#2C2C2A"]),
        ("blue", ["#E6F1FB", "#B5D4F4", "#85B7EB", "#378ADD", "#185FA5", "#0C447C", "#042C53"]),
        ("green", ["#EAF3DE", "#C0DD97", "#97C459", "#639922", "#3B6D11", "#27500A", "#173404"]),
        ("amber", ["#FAEEDA", "#FAC775", "#EF9F27", "#BA7517", "#854F0B", "#633806", "#412402"]),
        ("red", ["#FCEBEB", "#F7C1C1", "#F09595", "#E24B4A", "#A32D2D", "#791F1F", "#501313"]),
    ]

    /// Light: 50 fill, 600 stroke, 800 title, 600 subtitle. Dark: 800 fill, 200 stroke, 100 title, 200 subtitle.
    static var rampRules: String {
        ramps.map { name, s in
            """
            .c-\(name)>rect,.c-\(name)>circle,.c-\(name)>ellipse,rect.c-\(name),circle.c-\(name),ellipse.c-\(name){fill:\(s[0]);stroke:\(s[4])}
            .c-\(name)>.t,.c-\(name)>.th{fill:\(s[5])} .c-\(name)>.ts{fill:\(s[4])}
            @media (prefers-color-scheme: dark){
            .c-\(name)>rect,.c-\(name)>circle,.c-\(name)>ellipse,rect.c-\(name),circle.c-\(name),ellipse.c-\(name){fill:\(s[5]);stroke:\(s[2])}
            .c-\(name)>.t,.c-\(name)>.th{fill:\(s[1])} .c-\(name)>.ts{fill:\(s[2])}}
            """
        }.joined(separator: "\n")
    }

    static var stylesheet: String {
        """
        :root{color-scheme:light dark;
        --font-sans:-apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;--font-voice:"New York",Georgia,serif;
        --font-mono:"SF Mono",Menlo,monospace;--radius:8px;
        --pad-sm:8px;--pad-md:12px;--pad-lg:16px;--pad-xl:24px;--gap-xs:4px;--gap-sm:8px;--gap-md:12px;--gap-lg:16px;--gap-xl:24px;
        --surface-2:#FFFFFF;--surface-1:#FAF9F5;--surface-0:#F0EEE6;--bg-neutral:rgba(31,30,29,.06);
        --bg-accent:#E6F1FB;--bg-danger:#FCEBEB;--bg-success:#EAF3DE;--bg-warning:#FAEEDA;
        --text-primary:#1F1E1D;--text-secondary:#5F5E5A;--text-muted:#888780;
        --text-accent:#185FA5;--text-danger:#A32D2D;--text-success:#3B6D11;--text-warning:#854F0B;
        --border:rgba(31,30,29,.12);--border-strong:rgba(31,30,29,.24);--border-stronger:rgba(31,30,29,.4);
        --border-accent:#378ADD;--border-danger:#E24B4A;--border-success:#639922;--border-warning:#BA7517;}
        @media (prefers-color-scheme: dark){:root{
        --surface-2:#2C2C2A;--surface-1:#1F1E1D;--surface-0:#141413;--bg-neutral:rgba(255,255,255,.07);
        --bg-accent:#0C447C;--bg-danger:#501313;--bg-success:#173404;--bg-warning:#412402;
        --text-primary:#F1EFE8;--text-secondary:#B4B2A9;--text-muted:#888780;
        --text-accent:#85B7EB;--text-danger:#F09595;--text-success:#97C459;--text-warning:#EF9F27;
        --border:rgba(255,255,255,.12);--border-strong:rgba(255,255,255,.24);--border-stronger:rgba(255,255,255,.4);}}
        :root{--p:var(--text-primary);--s:var(--text-secondary);--t:var(--text-muted);--bg2:var(--surface-0);--b:var(--border)}
        html,body{margin:0;padding:0;background:transparent;color:var(--text-primary);font-family:var(--font-sans);
        font-size:16px;line-height:1.7;overflow:hidden}
        body>svg{display:block;width:100%;height:auto}
        h1{font-size:22px;font-weight:500}h2{font-size:18px;font-weight:500}h3{font-size:16px;font-weight:500}
        h1,h2,h3{color:var(--text-primary)}
        svg text{font-family:var(--font-sans)}
        .t{font-size:14px;fill:var(--text-primary)}.ts{font-size:12px;fill:var(--text-secondary)}
        .th{font-size:14px;font-weight:500;fill:var(--text-primary)}
        .box{fill:var(--surface-1);stroke:var(--border-strong)}
        .node{cursor:pointer}.node:hover{opacity:.82}
        .arr{stroke:var(--text-secondary);stroke-width:1.5;fill:none}
        marker path[stroke="context-stroke"]{stroke:var(--text-secondary)}
        .leader{stroke:var(--text-muted);stroke-width:.5;stroke-dasharray:3 3;fill:none}
        \(rampRules)
        """
    }

    static let script = """
        (function(){
          const post = (type, value) => window.webkit.messageHandlers.host.postMessage({type, value});
          window.sendPrompt = t => post('sendPrompt', String(t));
          window.openLink = u => post('openLink', String(u));
          const report = () => post('height', Math.ceil(document.documentElement.scrollHeight));
          addEventListener('load', () => { report(); new ResizeObserver(report).observe(document.body); });
          document.addEventListener('click', e => {
            const a = e.target.closest && e.target.closest('a[href]');
            if (a) { e.preventDefault(); post('openLink', a.href); }
          });
        })();
        """
}
