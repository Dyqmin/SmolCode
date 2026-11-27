import Testing
@testable import AppUI

struct VisualTests {
    @Test func svgSizesFromItsViewBox() {
        let r = VisualRow.svgRatio(#"<svg width="100%" viewBox="0 0 680 370" role="img">"#)
        #expect(abs((r ?? 0) - 680.0 / 370.0) < 0.0001)
        #expect(VisualRow.svgRatio(#"  <svg viewBox="0,0,400,200">"#) == 2)
        #expect(VisualRow.svgRatio("<div>html widget</div>") == nil)
        #expect(VisualRow.svgRatio(#"<svg viewBox="0 0 0 0">"#) == nil)
    }

    @Test func thePageLimitsTheNetworkToTheAllowlist() {
        let page = WidgetPage.html(for: "<svg></svg>")
        #expect(page.contains("default-src 'none'"))
        for origin in WidgetPage.allowedOrigins { #expect(page.contains(origin)) }
        #expect(page.contains("window.sendPrompt") && page.contains("<body><svg></svg></body>"))
        // Each ramp sets light and dark colors (guidelines: light 50/600/800, dark 800/200/100).
        #expect(WidgetPage.rampRules.contains(".c-gray>rect") && WidgetPage.ramps.count == 9)
    }
}
