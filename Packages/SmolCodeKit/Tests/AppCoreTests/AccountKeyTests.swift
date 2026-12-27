import AppCore
import Testing

struct AccountKeyTests {
    @Test func itsTextReadsBack() {
        for key in [AccountKey(.codex), AccountKey(.claudeCode, account: 7)] { #expect(AccountKey(text: key.text) == key) }
        #expect(AccountKey(.codex).text == "codex:default")
        for text in ["codex", "codex:x", "other:1", "1"] { #expect(AccountKey(text: text) == nil) }
    }
}
