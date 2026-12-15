import AppKit
import Layouts
import Testing
@testable import AppUI

/// The Core Text layout of reply text (ADR 0160) matches TextKit's, line for line, at every width: a live resize draws
/// with it and TextKit takes over when it ends, so any difference would move the text.
@MainActor
struct ReplyFastTextTests {
    static let samples: [String] = [
#"""
## Step 1: what changed

Cache session reply layout selection token render height column stream cache session reply layout. The fix lives in `ReplyText.swift` and **keeps** the *existing* look. See the [design notes](https://example.com/notes/0) for layout selection token render height column stream cache session.

- **First point**: Session reply layout selection token render height column stream cache session reply layout selection token render height column.
- Second point with `inline_code()` and a longer tail. Reply layout selection token render height column stream cache session reply layout selection token render height column stream cache session reply layout.
  - Nested detail: Selection token render height column stream cache session reply layout.
- Third point. Token render height column stream cache session reply.

```swift
struct Reply {
    let blocks: [MarkdownBlock]
    func height(at width: CGFloat) -> CGFloat { // step 0
        ReplyTextCache.height(document, width: width)
    }
}
```

| File | Change | Lines |
|---|---|---|
| `ReplyText.swift` | new renderer | 420 |
| `TranscriptRowView.swift` | switch | 4 |
| `MarkdownBlocks.swift` | Hashable | 1 |

1. Ordered one. Height column stream cache session reply layout selection token render height column.
2. Ordered two.

Column stream cache session reply layout selection token render height column stream cache session reply layout selection token render height. Stream cache session reply layout selection token render height column stream.
"""#,
#"""
## Step 2: what changed

Session reply layout selection token render height column stream cache session reply layout selection. The fix lives in `ReplyText.swift` and **keeps** the *existing* look. See the [design notes](https://example.com/notes/1) for selection token render height column stream cache session reply.

- **First point**: Reply layout selection token render height column stream cache session reply layout selection token render height column stream.
- Second point with `inline_code()` and a longer tail. Layout selection token render height column stream cache session reply layout selection token render height column stream cache session reply layout selection.
  - Nested detail: Token render height column stream cache session reply layout selection.
- Third point. Render height column stream cache session reply layout.

> Height column stream cache session reply layout selection token render height column stream cache session reply.

---

1. Ordered one. Column stream cache session reply layout selection token render height column stream.
2. Ordered two.

Stream cache session reply layout selection token render height column stream cache session reply layout selection token render height column. Cache session reply layout selection token render height column stream cache.
"""#,
#"""
## Step 3: what changed

Reply layout selection token render height column stream cache session reply layout selection token. The fix lives in `ReplyText.swift` and **keeps** the *existing* look. See the [design notes](https://example.com/notes/2) for token render height column stream cache session reply layout.

- **First point**: Layout selection token render height column stream cache session reply layout selection token render height column stream cache.
- Second point with `inline_code()` and a longer tail. Selection token render height column stream cache session reply layout selection token render height column stream cache session reply layout selection token.
  - Nested detail: Render height column stream cache session reply layout selection token.
- Third point. Height column stream cache session reply layout selection.

```swift
struct Reply {
    let blocks: [MarkdownBlock]
    func height(at width: CGFloat) -> CGFloat { // step 2
        ReplyTextCache.height(document, width: width)
    }
}
```

1. Ordered one. Stream cache session reply layout selection token render height column stream cache.
2. Ordered two.

Cache session reply layout selection token render height column stream cache session reply layout selection token render height column stream. Session reply layout selection token render height column stream cache session.
"""#,
#"""
## Step 4: what changed

Layout selection token render height column stream cache session reply layout selection token render. The fix lives in `ReplyText.swift` and **keeps** the *existing* look. See the [design notes](https://example.com/notes/3) for render height column stream cache session reply layout selection.

- **First point**: Selection token render height column stream cache session reply layout selection token render height column stream cache session.
- Second point with `inline_code()` and a longer tail. Token render height column stream cache session reply layout selection token render height column stream cache session reply layout selection token render.
  - Nested detail: Height column stream cache session reply layout selection token render.
- Third point. Column stream cache session reply layout selection token.

| File | Change | Lines |
|---|---|---|
| `ReplyText.swift` | new renderer | 420 |
| `TranscriptRowView.swift` | switch | 4 |
| `MarkdownBlocks.swift` | Hashable | 4 |

1. Ordered one. Cache session reply layout selection token render height column stream cache session.
2. Ordered two.

Session reply layout selection token render height column stream cache session reply layout selection token render height column stream cache. Reply layout selection token render height column stream cache session reply.
"""#,
#"""
## Step 5: what changed

Selection token render height column stream cache session reply layout selection token render height. The fix lives in `ReplyText.swift` and **keeps** the *existing* look. See the [design notes](https://example.com/notes/4) for height column stream cache session reply layout selection token.

- **First point**: Token render height column stream cache session reply layout selection token render height column stream cache session reply.
- Second point with `inline_code()` and a longer tail. Render height column stream cache session reply layout selection token render height column stream cache session reply layout selection token render height.
  - Nested detail: Column stream cache session reply layout selection token render height.
- Third point. Stream cache session reply layout selection token render.

```swift
struct Reply {
    let blocks: [MarkdownBlock]
    func height(at width: CGFloat) -> CGFloat { // step 4
        ReplyTextCache.height(document, width: width)
    }
}
```

1. Ordered one. Session reply layout selection token render height column stream cache session reply.
2. Ordered two.

Reply layout selection token render height column stream cache session reply layout selection token render height column stream cache session. Layout selection token render height column stream cache session reply layout.
"""#,
#"""
## Step 6: what changed

Token render height column stream cache session reply layout selection token render height column. The fix lives in `ReplyText.swift` and **keeps** the *existing* look. See the [design notes](https://example.com/notes/5) for column stream cache session reply layout selection token render.

- **First point**: Render height column stream cache session reply layout selection token render height column stream cache session reply layout.
- Second point with `inline_code()` and a longer tail. Height column stream cache session reply layout selection token render height column stream cache session reply layout selection token render height column.
  - Nested detail: Stream cache session reply layout selection token render height column.
- Third point. Cache session reply layout selection token render height.

> Session reply layout selection token render height column stream cache session reply layout selection token render.

---

1. Ordered one. Reply layout selection token render height column stream cache session reply layout.
2. Ordered two.

Layout selection token render height column stream cache session reply layout selection token render height column stream cache session reply. Selection token render height column stream cache session reply layout selection.
"""#,
#"""
**Part 1.** The agreement returns modal legacy value session controller template campaign. Campaign checkbox frontend setting license renders endpoint token step server cached. Server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:100`](/Users/test/code/long-replies/src/Global0.cs) and `GetLicenseAgreementText(appCode: "0")`, which reads `OFFR_LICENSE_0` from `WebAppSettings.config`.

**Part 2.** Campaign checkbox frontend setting license renders endpoint token step server cached. Server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:101`](/Users/test/code/long-replies/src/Global1.cs) and `GetLicenseAgreementText(appCode: "1")`, which reads `OFFR_LICENSE_1` from `WebAppSettings.config`.

1. Campaign checkbox frontend setting license renders endpoint token step server cached the agreement returns. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Server cached the agreement returns modal legacy value session controller template campaign checkbox frontend. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Controller template campaign checkbox frontend setting license renders endpoint token step server cached the. It posts `CampaignAgreement` with `CampaignId: 3`.

**Part 3.** Server cached the agreement returns modal legacy value session controller template campaign. Controller template campaign checkbox frontend setting license renders endpoint token step server cached. Token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:102`](/Users/test/code/long-replies/src/Global2.cs) and `GetLicenseAgreementText(appCode: "2")`, which reads `OFFR_LICENSE_2` from `WebAppSettings.config`.

```csharp
public string GetLicenseAgreementText(string appCode) // 0
{
    return _cache.Get(appCode) ?? _service.Load(appCode);
}
```

**Part 4.** Controller template campaign checkbox frontend setting license renders endpoint token step server cached. Token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:103`](/Users/test/code/long-replies/src/Global3.cs) and `GetLicenseAgreementText(appCode: "3")`, which reads `OFFR_LICENSE_3` from `WebAppSettings.config`.
"""#,
#"""
**Part 2.** Campaign checkbox frontend setting license renders endpoint token step server cached. Server cached the agreement returns modal legacy value session controller template campaign. Controller template campaign checkbox frontend setting license renders endpoint token step server cached. See [`GlobalController.cs:101`](/Users/test/code/long-replies/src/Global1.cs) and `GetLicenseAgreementText(appCode: "1")`, which reads `OFFR_LICENSE_1` from `WebAppSettings.config`.

**Part 3.** Server cached the agreement returns modal legacy value session controller template campaign. Controller template campaign checkbox frontend setting license renders endpoint token step server cached. See [`GlobalController.cs:102`](/Users/test/code/long-replies/src/Global2.cs) and `GetLicenseAgreementText(appCode: "2")`, which reads `OFFR_LICENSE_2` from `WebAppSettings.config`.

1. Server cached the agreement returns modal legacy value session controller template campaign checkbox frontend. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Controller template campaign checkbox frontend setting license renders endpoint token step server cached the. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Token step server cached the agreement returns modal legacy value session controller template campaign. It posts `CampaignAgreement` with `CampaignId: 3`.
4. Value session controller template campaign checkbox frontend setting license renders endpoint token step server. It posts `CampaignAgreement` with `CampaignId: 4`.

**Part 4.** Controller template campaign checkbox frontend setting license renders endpoint token step server cached. Token step server cached the agreement returns modal legacy value session controller template campaign. Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:103`](/Users/test/code/long-replies/src/Global3.cs) and `GetLicenseAgreementText(appCode: "3")`, which reads `OFFR_LICENSE_3` from `WebAppSettings.config`.

**Part 5.** Token step server cached the agreement returns modal legacy value session controller template campaign. Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:104`](/Users/test/code/long-replies/src/Global4.cs) and `GetLicenseAgreementText(appCode: "4")`, which reads `OFFR_LICENSE_4` from `WebAppSettings.config`.
"""#,
#"""
**Part 3.** Server cached the agreement returns modal legacy value session controller template campaign. Controller template campaign checkbox frontend setting license renders endpoint token step server cached. Token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:102`](/Users/test/code/long-replies/src/Global2.cs) and `GetLicenseAgreementText(appCode: "2")`, which reads `OFFR_LICENSE_2` from `WebAppSettings.config`.

**Part 4.** Controller template campaign checkbox frontend setting license renders endpoint token step server cached. Token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:103`](/Users/test/code/long-replies/src/Global3.cs) and `GetLicenseAgreementText(appCode: "3")`, which reads `OFFR_LICENSE_3` from `WebAppSettings.config`.

1. Controller template campaign checkbox frontend setting license renders endpoint token step server cached the. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Token step server cached the agreement returns modal legacy value session controller template campaign. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Value session controller template campaign checkbox frontend setting license renders endpoint token step server. It posts `CampaignAgreement` with `CampaignId: 3`.
4. Renders endpoint token step server cached the agreement returns modal legacy value session controller. It posts `CampaignAgreement` with `CampaignId: 4`.
5. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token. It posts `CampaignAgreement` with `CampaignId: 5`.

**Part 5.** Token step server cached the agreement returns modal legacy value session controller template campaign. Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:104`](/Users/test/code/long-replies/src/Global4.cs) and `GetLicenseAgreementText(appCode: "4")`, which reads `OFFR_LICENSE_4` from `WebAppSettings.config`.

**Part 6.** Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:105`](/Users/test/code/long-replies/src/Global5.cs) and `GetLicenseAgreementText(appCode: "5")`, which reads `OFFR_LICENSE_5` from `WebAppSettings.config`.
"""#,
#"""
**Part 4.** Controller template campaign checkbox frontend setting license renders endpoint token step server cached. Token step server cached the agreement returns modal legacy value session controller template campaign. Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. See [`GlobalController.cs:103`](/Users/test/code/long-replies/src/Global3.cs) and `GetLicenseAgreementText(appCode: "3")`, which reads `OFFR_LICENSE_3` from `WebAppSettings.config`.

**Part 5.** Token step server cached the agreement returns modal legacy value session controller template campaign. Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. See [`GlobalController.cs:104`](/Users/test/code/long-replies/src/Global4.cs) and `GetLicenseAgreementText(appCode: "4")`, which reads `OFFR_LICENSE_4` from `WebAppSettings.config`.

1. Token step server cached the agreement returns modal legacy value session controller template campaign. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Value session controller template campaign checkbox frontend setting license renders endpoint token step server. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Renders endpoint token step server cached the agreement returns modal legacy value session controller. It posts `CampaignAgreement` with `CampaignId: 3`.

**Part 6.** Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. See [`GlobalController.cs:105`](/Users/test/code/long-replies/src/Global5.cs) and `GetLicenseAgreementText(appCode: "5")`, which reads `OFFR_LICENSE_5` from `WebAppSettings.config`.

```csharp
public string GetLicenseAgreementText(string appCode) // 3
{
    return _cache.Get(appCode) ?? _service.Load(appCode);
}
```

**Part 7.** Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:106`](/Users/test/code/long-replies/src/Global6.cs) and `GetLicenseAgreementText(appCode: "6")`, which reads `OFFR_LICENSE_6` from `WebAppSettings.config`.
"""#,
#"""
```swift
let starts = "with code"
```

Then text.
"""#,
#"""
Text first.

```
ends with code

  indented line
```
"""#,
#"""
# H1 heading that is long enough to wrap in a narrow column

### H3 with `code` inside

Body.
"""#,
#"""
`only_a_long_code_span_that_fills_the_whole_line_and_wraps_around_it/and/more/path/segments.swift`
"""#,
#"""
- a
  - nested item with **bold** and *italic* and `code`
    - deeper item that wraps across a couple of lines here
- b

1. one
2. two
10. ten
"""#,
#"""
> a quote that is long enough to wrap across a couple of lines in a narrow column

---

After the rule.
"""#,
#"""
Averyveryveryveryveryveryveryveryveryveryveryveryverylongwordwithoutanyspacesthatcannotbreak and more.
"""#,
#"""
Line with ~~strike~~ and a [link to somewhere](https://example.com/a/very/long/path) in it.
"""#
,
#"""
**Part 5.** Token step server cached the agreement returns modal legacy value session controller template campaign. Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:104`](/Users/test/code/long-replies/src/Global4.cs) and `GetLicenseAgreementText(appCode: "4")`, which reads `OFFR_LICENSE_4` from `WebAppSettings.config`.

**Part 6.** Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:105`](/Users/test/code/long-replies/src/Global5.cs) and `GetLicenseAgreementText(appCode: "5")`, which reads `OFFR_LICENSE_5` from `WebAppSettings.config`.

1. Value session controller template campaign checkbox frontend setting license renders endpoint token step server. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Renders endpoint token step server cached the agreement returns modal legacy value session controller. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token. It posts `CampaignAgreement` with `CampaignId: 3`.
4. Setting license renders endpoint token step server cached the agreement returns modal legacy value. It posts `CampaignAgreement` with `CampaignId: 4`.

**Part 7.** Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:106`](/Users/test/code/long-replies/src/Global6.cs) and `GetLicenseAgreementText(appCode: "6")`, which reads `OFFR_LICENSE_6` from `WebAppSettings.config`.

**Part 8.** Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:107`](/Users/test/code/long-replies/src/Global7.cs) and `GetLicenseAgreementText(appCode: "7")`, which reads `OFFR_LICENSE_7` from `WebAppSettings.config`.
"""#,
#"""
**Part 6.** Value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. See [`GlobalController.cs:105`](/Users/test/code/long-replies/src/Global5.cs) and `GetLicenseAgreementText(appCode: "5")`, which reads `OFFR_LICENSE_5` from `WebAppSettings.config`.

**Part 7.** Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. See [`GlobalController.cs:106`](/Users/test/code/long-replies/src/Global6.cs) and `GetLicenseAgreementText(appCode: "6")`, which reads `OFFR_LICENSE_6` from `WebAppSettings.config`.

1. Renders endpoint token step server cached the agreement returns modal legacy value session controller. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Setting license renders endpoint token step server cached the agreement returns modal legacy value. It posts `CampaignAgreement` with `CampaignId: 3`.
4. Agreement returns modal legacy value session controller template campaign checkbox frontend setting license renders. It posts `CampaignAgreement` with `CampaignId: 4`.
5. Checkbox frontend setting license renders endpoint token step server cached the agreement returns modal. It posts `CampaignAgreement` with `CampaignId: 5`.

**Part 8.** Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. Cached the agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:107`](/Users/test/code/long-replies/src/Global7.cs) and `GetLicenseAgreementText(appCode: "7")`, which reads `OFFR_LICENSE_7` from `WebAppSettings.config`.

**Part 9.** Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:108`](/Users/test/code/long-replies/src/Global8.cs) and `GetLicenseAgreementText(appCode: "8")`, which reads `OFFR_LICENSE_8` from `WebAppSettings.config`.
"""#,
#"""
**Part 7.** Renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:106`](/Users/test/code/long-replies/src/Global6.cs) and `GetLicenseAgreementText(appCode: "6")`, which reads `OFFR_LICENSE_6` from `WebAppSettings.config`.

**Part 8.** Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. See [`GlobalController.cs:107`](/Users/test/code/long-replies/src/Global7.cs) and `GetLicenseAgreementText(appCode: "7")`, which reads `OFFR_LICENSE_7` from `WebAppSettings.config`.

1. Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Setting license renders endpoint token step server cached the agreement returns modal legacy value. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Agreement returns modal legacy value session controller template campaign checkbox frontend setting license renders. It posts `CampaignAgreement` with `CampaignId: 3`.

**Part 9.** Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:108`](/Users/test/code/long-replies/src/Global8.cs) and `GetLicenseAgreementText(appCode: "8")`, which reads `OFFR_LICENSE_8` from `WebAppSettings.config`.

```csharp
public string GetLicenseAgreementText(string appCode) // 6
{
    return _cache.Get(appCode) ?? _service.Load(appCode);
}
```

**Part 10.** Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:109`](/Users/test/code/long-replies/src/Global9.cs) and `GetLicenseAgreementText(appCode: "9")`, which reads `OFFR_LICENSE_9` from `WebAppSettings.config`.
"""#,
#"""
**Part 8.** Modal legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached. Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:107`](/Users/test/code/long-replies/src/Global7.cs) and `GetLicenseAgreementText(appCode: "7")`, which reads `OFFR_LICENSE_7` from `WebAppSettings.config`.

**Part 9.** Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:108`](/Users/test/code/long-replies/src/Global8.cs) and `GetLicenseAgreementText(appCode: "8")`, which reads `OFFR_LICENSE_8` from `WebAppSettings.config`.

1. Setting license renders endpoint token step server cached the agreement returns modal legacy value. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Agreement returns modal legacy value session controller template campaign checkbox frontend setting license renders. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Checkbox frontend setting license renders endpoint token step server cached the agreement returns modal. It posts `CampaignAgreement` with `CampaignId: 3`.
4. Cached the agreement returns modal legacy value session controller template campaign checkbox frontend setting. It posts `CampaignAgreement` with `CampaignId: 4`.

**Part 10.** Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:109`](/Users/test/code/long-replies/src/Global9.cs) and `GetLicenseAgreementText(appCode: "9")`, which reads `OFFR_LICENSE_9` from `WebAppSettings.config`.

**Part 11.** Checkbox frontend setting license renders endpoint token step server cached the. Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. Session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:110`](/Users/test/code/long-replies/src/Global10.cs) and `GetLicenseAgreementText(appCode: "10")`, which reads `OFFR_LICENSE_10` from `WebAppSettings.config`.
"""#,
#"""
**Part 9.** Setting license renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign. Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:108`](/Users/test/code/long-replies/src/Global8.cs) and `GetLicenseAgreementText(appCode: "8")`, which reads `OFFR_LICENSE_8` from `WebAppSettings.config`.

**Part 10.** Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:109`](/Users/test/code/long-replies/src/Global9.cs) and `GetLicenseAgreementText(appCode: "9")`, which reads `OFFR_LICENSE_9` from `WebAppSettings.config`.

1. Agreement returns modal legacy value session controller template campaign checkbox frontend setting license renders. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Checkbox frontend setting license renders endpoint token step server cached the agreement returns modal. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Cached the agreement returns modal legacy value session controller template campaign checkbox frontend setting. It posts `CampaignAgreement` with `CampaignId: 3`.
4. Template campaign checkbox frontend setting license renders endpoint token step server cached the agreement. It posts `CampaignAgreement` with `CampaignId: 4`.
5. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. It posts `CampaignAgreement` with `CampaignId: 5`.

**Part 11.** Checkbox frontend setting license renders endpoint token step server cached the. Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. Session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:110`](/Users/test/code/long-replies/src/Global10.cs) and `GetLicenseAgreementText(appCode: "10")`, which reads `OFFR_LICENSE_10` from `WebAppSettings.config`.

**Part 12.** Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:111`](/Users/test/code/long-replies/src/Global11.cs) and `GetLicenseAgreementText(appCode: "11")`, which reads `OFFR_LICENSE_11` from `WebAppSettings.config`.
"""#,
#"""
**Part 10.** Agreement returns modal legacy value session controller template campaign checkbox. Checkbox frontend setting license renders endpoint token step server cached the. Cached the agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:109`](/Users/test/code/long-replies/src/Global9.cs) and `GetLicenseAgreementText(appCode: "9")`, which reads `OFFR_LICENSE_9` from `WebAppSettings.config`.

**Part 11.** Checkbox frontend setting license renders endpoint token step server cached the. Cached the agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:110`](/Users/test/code/long-replies/src/Global10.cs) and `GetLicenseAgreementText(appCode: "10")`, which reads `OFFR_LICENSE_10` from `WebAppSettings.config`.

1. Checkbox frontend setting license renders endpoint token step server cached the agreement returns modal. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Cached the agreement returns modal legacy value session controller template campaign checkbox frontend setting. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Template campaign checkbox frontend setting license renders endpoint token step server cached the agreement. It posts `CampaignAgreement` with `CampaignId: 3`.

**Part 12.** Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:111`](/Users/test/code/long-replies/src/Global11.cs) and `GetLicenseAgreementText(appCode: "11")`, which reads `OFFR_LICENSE_11` from `WebAppSettings.config`.

```csharp
public string GetLicenseAgreementText(string appCode) // 9
{
    return _cache.Get(appCode) ?? _service.Load(appCode);
}
```

**Part 13.** Template campaign checkbox frontend setting license renders endpoint token step server cached the. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. Session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:112`](/Users/test/code/long-replies/src/Global12.cs) and `GetLicenseAgreementText(appCode: "12")`, which reads `OFFR_LICENSE_12` from `WebAppSettings.config`.
"""#,
#"""
**Part 11.** Checkbox frontend setting license renders endpoint token step server cached the. Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:110`](/Users/test/code/long-replies/src/Global10.cs) and `GetLicenseAgreementText(appCode: "10")`, which reads `OFFR_LICENSE_10` from `WebAppSettings.config`.

**Part 12.** Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:111`](/Users/test/code/long-replies/src/Global11.cs) and `GetLicenseAgreementText(appCode: "11")`, which reads `OFFR_LICENSE_11` from `WebAppSettings.config`.

1. Cached the agreement returns modal legacy value session controller template campaign checkbox frontend setting. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Template campaign checkbox frontend setting license renders endpoint token step server cached the agreement. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. It posts `CampaignAgreement` with `CampaignId: 3`.
4. Session controller template campaign checkbox frontend setting license renders endpoint token step server cached. It posts `CampaignAgreement` with `CampaignId: 4`.

**Part 13.** Template campaign checkbox frontend setting license renders endpoint token step server cached the. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. Session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. Endpoint token step server cached the agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:112`](/Users/test/code/long-replies/src/Global12.cs) and `GetLicenseAgreementText(appCode: "12")`, which reads `OFFR_LICENSE_12` from `WebAppSettings.config`.

**Part 14.** Step server cached the agreement returns modal legacy value session controller template campaign checkbox. Session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. Endpoint token step server cached the agreement returns modal legacy value session controller template campaign checkbox. Legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. See [`GlobalController.cs:113`](/Users/test/code/long-replies/src/Global13.cs) and `GetLicenseAgreementText(appCode: "13")`, which reads `OFFR_LICENSE_13` from `WebAppSettings.config`.
"""#,
#"""
**Part 12.** Cached the agreement returns modal legacy value session controller template campaign checkbox. Template campaign checkbox frontend setting license renders endpoint token step server cached the. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:111`](/Users/test/code/long-replies/src/Global11.cs) and `GetLicenseAgreementText(appCode: "11")`, which reads `OFFR_LICENSE_11` from `WebAppSettings.config`.

**Part 13.** Template campaign checkbox frontend setting license renders endpoint token step server cached the. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:112`](/Users/test/code/long-replies/src/Global12.cs) and `GetLicenseAgreementText(appCode: "12")`, which reads `OFFR_LICENSE_12` from `WebAppSettings.config`.

1. Template campaign checkbox frontend setting license renders endpoint token step server cached the agreement. It posts `CampaignAgreement` with `CampaignId: 1`.
2. Step server cached the agreement returns modal legacy value session controller template campaign checkbox. It posts `CampaignAgreement` with `CampaignId: 2`.
3. Session controller template campaign checkbox frontend setting license renders endpoint token step server cached. It posts `CampaignAgreement` with `CampaignId: 3`.
4. Endpoint token step server cached the agreement returns modal legacy value session controller template. It posts `CampaignAgreement` with `CampaignId: 4`.
5. Legacy value session controller template campaign checkbox frontend setting license renders endpoint token step. It posts `CampaignAgreement` with `CampaignId: 5`.

**Part 14.** Step server cached the agreement returns modal legacy value session controller template campaign checkbox. Session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. Endpoint token step server cached the agreement returns modal legacy value session controller template campaign checkbox. Legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. License renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign checkbox. See [`GlobalController.cs:113`](/Users/test/code/long-replies/src/Global13.cs) and `GetLicenseAgreementText(appCode: "13")`, which reads `OFFR_LICENSE_13` from `WebAppSettings.config`.

**Part 15.** Session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. Endpoint token step server cached the agreement returns modal legacy value session controller template campaign checkbox. Legacy value session controller template campaign checkbox frontend setting license renders endpoint token step server cached the. License renders endpoint token step server cached the agreement returns modal legacy value session controller template campaign checkbox. Returns modal legacy value session controller template campaign checkbox frontend. See [`GlobalController.cs:114`](/Users/test/code/long-replies/src/Global14.cs) and `GetLicenseAgreementText(appCode: "14")`, which reads `OFFR_LICENSE_14` from `WebAppSettings.config`.
"""#,
#"""
Zażółć gęślą jaźń — to jest **pogrubiony** tekst z `kodem` i polskimi znakami: ąęśćżźółń ĄĘŚĆŻŹÓŁŃ, który zawija się w wąskiej kolumnie… dalej.
"""#,
#"""
✅ Done: the build passes 🎉 and the tests too (42/42) — see https://github.com/example/repo/pull/1234#issuecomment-987654321 for details.
"""#,
#"""
Numbers 1,234.56 and 7.8% plus a path /Users/test/code/long-replies/src/very/deep/folder/File.swift:120 and an email test@example.com end.
"""#,
#"""
- [ ] unchecked task with a long description that wraps onto another line
- [x] checked task

> **Note:** quoted *emphasis* and `code` in a quote that wraps across lines.
"""#,
#"""
Text before.

| A | B |
|---|---|
| one | two |
| a cell that is long enough to wrap across several lines in a narrow column | `code_only_cell()` |
"""#,
#"""
| Starts | With |
|---|---|
| a | table |

Then text.
"""#,
#"""
| File | Change | Lines |
|---|---|---|
| `ReplyText.swift` | new renderer | 420 |

| Second | Table |
|---|---|
| x | y |

After **both** tables.
"""#,
#"""
| Name | Kind | Notes |
|---|---|---|
| a | b | c |
| `an_unbreakable_identifier_much_wider_than_its_column_ever_is` | x | wide words in a later row |
| last | `y` | **z** |
"""#,
#"""
Intro with `code`.

| Key | Value with a [link](https://example.com) |
|---|---|
| `GetLicenseAgreementText(appCode: "1")` | **bold** and *italic* text that wraps around |

- then a list item
"""#
    ]

    @Test func linesMatchTextKitAtEveryWidth() throws {
        let style = ReplyTextStyle(Theme.default)
        var checked = 0, mismatches: [String] = []
        var failedAt: [Int: Set<Int>] = [:]  // the widths each sample failed at, for the report
        for (n, md) in Self.samples.enumerated() {
            let text = ReplyTextBuilder.attributed(MarkdownBlocks.parse(md), style: style)
            let fast = try #require(ReplyFastText.make(text), "sample \(n) is laid out")
            let storage = NSTextStorage(attributedString: text)
            let layout = ReplyLayoutManager()
            storage.addLayoutManager(layout)
            let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            for w in stride(from: 180, through: 760, by: 3) {
                let width = CGFloat(w)
                container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
                layout.ensureLayout(for: container)
                var expected: [(NSRange, NSRect, NSRect, CGFloat)] = []
                var g = 0
                while g < layout.numberOfGlyphs {
                    var glyphs = NSRange()
                    let fragment = layout.lineFragmentRect(forGlyphAt: g, effectiveRange: &glyphs)
                    let used = layout.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
                    var chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                    if NSMaxRange(chars) > 0, NSMaxRange(chars) <= text.length,
                       (text.string as NSString).character(at: NSMaxRange(chars) - 1) == 0x0A { chars.length -= 1 }
                    expected.append((chars, fragment, used, fragment.minY + layout.location(forGlyphAt: g).y))
                    g = NSMaxRange(glyphs)
                }
                let lines = fast.lines(width: width)
                checked += 1
                func fail(_ what: String) {
                    failedAt[n, default: []].insert(w)
                    if mismatches.count < 12 { mismatches.append("sample \(n) width \(w): \(what)") }
                }
                guard lines.count == expected.count else { fail("\(lines.count) lines, TextKit \(expected.count)"); continue }
                for (i, (line, e)) in zip(lines, expected).enumerated() {
                    if line.range != e.0 {
                        let ns = text.string as NSString
                        let a = ns.substring(with: line.range).unicodeScalars.map { $0.value < 0x80 ? String($0) : String(format: "<%04X>", $0.value) }.joined()
                        let b = ns.substring(with: e.0).unicodeScalars.map { $0.value < 0x80 ? String($0) : String(format: "<%04X>", $0.value) }.joined()
                        fail("line \(i) chars \(line.range) vs \(e.0)\n   CT: [\(a)]\n   TK: [\(b)]"); break
                    }
                    if abs(line.top - e.1.minY) > 0.01 || abs(line.height - e.1.height) > 0.01 {
                        fail("line \(i) fragment \(line.top) h \(line.height) vs \(e.1.minY) h \(e.1.height)"); break
                    }
                    if abs(line.usedTop - e.2.minY) > 0.01 || abs(line.usedHeight - e.2.height) > 0.01 || abs(line.x - e.2.minX) > 0.01 {
                        fail("line \(i) used \(line.x),\(line.usedTop) h \(line.usedHeight) vs \(e.2.minX),\(e.2.minY) h \(e.2.height)"); break
                    }
                    // An empty line (code) draws nothing at its baseline; TextKit puts its newline's lower.
                    if line.range.length > 0, abs(line.baseline - e.3) > 0.01 { fail("line \(i) baseline \(line.baseline) vs \(e.3)"); break }
                }
                let height = ceil(layout.usedRect(for: container).height)
                if fast.height(width: width) != height { fail("height \(fast.height(width: width)) vs \(height)") }
            }
        }
        let summary = failedAt.keys.sorted().map { "s\($0): \(failedAt[$0]!.count) widths \(failedAt[$0]!.min()!)-\(failedAt[$0]!.max()!)" }.joined(separator: ", ")
        let report = "\(mismatches.count) mismatches in \(checked) layouts (\(summary)):\n" + mismatches.joined(separator: "\n")
        #expect(mismatches.isEmpty, Comment(rawValue: report))
    }

    /// Drawn pixel for pixel like the text view (TextKit and `ReplyLayoutManager`), cards, chips, bars, rules and markers
    /// included. Links and strikethrough are left out: Core Text draws a link's underline a point lower and a
    /// strikethrough a point longer, the known differences (only while a resize goes on).
    @Test func drawsLikeTheTextView() throws {
        let md = #"""
## Step 120: what changed

Stream cache session reply layout selection token render height column stream cache session reply. The fix lives in `ReplyText.swift` and **keeps** the *existing* look. See the design notes for reply layout selection token render height column stream cache.

- **First point**: Cache session reply layout selection token render height column stream cache session reply layout selection token render height.
- Second point with `inline_code()` and a longer tail. Session reply layout selection token render height column stream cache session reply layout selection token render height column stream cache session reply.
  - Nested detail: Layout selection token render height column stream cache session reply.
- Third point. Selection token render height column stream cache session.

```swift
struct Reply {
    let blocks: [MarkdownBlock]
    func height(at width: CGFloat) -> CGFloat { // step 119
        ReplyTextCache.height(document, width: width)
    }
}
```


> Token render height column stream cache session reply layout selection token render height column stream cache.

---

1. Ordered one. Render height column stream cache session reply layout selection token render height.
2. Ordered two.

Height column stream cache session reply layout selection token render height column stream cache session reply layout selection token render. Column stream cache session reply layout selection token render height column.

1. one
2. two
10. ten
- [ ] todo
- [x] done

Text with words and `chip_one()` and `chip_two`.

| File | Change | Lines |
|---|---|---|
| `ReplyText.swift` | a renderer whose cell wraps across lines | 420 |
| `TranscriptRowView.swift` | switch | 4 |

```
no language
```

"""#
        let style = ReplyTextStyle(Theme.default)
        let text = ReplyTextBuilder.attributed(MarkdownBlocks.parse(md), style: style)
        let fast = try #require(ReplyFastText.make(text))
        let width: CGFloat = 520, height = fast.height(width: width)
        let view = ReplyNSTextView()
        view.replyLayout?.style = style
        view.textStorage?.setAttributedString(text)
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        func bitmap() -> NSBitmapImageRep {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * 2), pixelsHigh: Int(height * 2), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = NSSize(width: width, height: height)
            return rep
        }
        let textKit = bitmap()
        view.cacheDisplay(in: view.bounds, to: textKit)
        let coreText = bitmap()
        let context = try #require(NSGraphicsContext(bitmapImageRep: coreText))
        NSGraphicsContext.saveGraphicsState()
        context.cgContext.translateBy(x: 0, y: height)
        context.cgContext.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
        fast.draw(width: width, dirty: NSRect(x: 0, y: 0, width: width, height: height), style: style)
        NSGraphicsContext.restoreGraphicsState()
        var differing: [String] = []
        for y in 0..<textKit.pixelsHigh {
            for x in 0..<textKit.pixelsWide where textKit.colorAt(x: x, y: y) != coreText.colorAt(x: x, y: y) {
                differing.append("(\(x), \(y)) \(textKit.colorAt(x: x, y: y)?.description ?? "-") vs \(coreText.colorAt(x: x, y: y)?.description ?? "-")")
            }
        }
        #expect(differing.isEmpty, Comment(rawValue: "\(differing.count) pixels differ: " + differing.prefix(8).joined(separator: "; ")))
    }
}
