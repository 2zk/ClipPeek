import XCTest
@testable import ClipPeekCore

/// パネル（SPEC 5.3、5.6、11.1）
final class PanelFeatureTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func text(_ s: String, app: String? = nil, ago: TimeInterval = 0) -> ClipItem {
        ClipItem(kind: .text, createdAt: now.addingTimeInterval(-ago), sourceBundleID: app, text: s, contentHash: ClipItem.textHash(s))
    }

    func testFilterByKindAndLength() {
        var f = HistoryFilter()
        XCTAssertFalse(f.isActive)
        f.kind = .url
        XCTAssertTrue(f.matches(text("https://example.com"), now: now))
        XCTAssertFalse(f.matches(text("hello"), now: now))
        f.kind = .color
        XCTAssertTrue(f.matches(text("#FF9500"), now: now))
        f = HistoryFilter()
        f.length = .long
        XCTAssertFalse(f.matches(text("short"), now: now))
        XCTAssertTrue(f.matches(text(String(repeating: "あ", count: 1200)), now: now))
        // 種類や文字数を絞ると、画像は外れる
        XCTAssertFalse(f.matches(ClipItem(kind: .image, contentHash: "i:x"), now: now))
    }

    func testFilterByAppAndPeriod() {
        var f = HistoryFilter()
        f.app = "com.apple.Safari"
        XCTAssertTrue(f.matches(text("a", app: "com.apple.Safari"), now: now))
        XCTAssertFalse(f.matches(text("a", app: "com.apple.Terminal"), now: now))
        f = HistoryFilter()
        f.period = .week
        XCTAssertTrue(f.matches(text("a", ago: 6 * 86400), now: now))
        XCTAssertFalse(f.matches(text("a", ago: 8 * 86400), now: now))
        f.period = .today
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let start = cal.startOfDay(for: now)
        XCTAssertTrue(f.matches(text("a", ago: now.timeIntervalSince(start) - 1), now: now, calendar: cal))
        XCTAssertFalse(f.matches(text("a", ago: now.timeIntervalSince(start) + 1), now: now, calendar: cal))
    }

    func testFilterByFolder() {
        let item = ClipItem(kind: .file, files: [FileRef(originalPath: "/Users/a/Downloads/案件A/見積書.pdf")], contentHash: "f:1")
        var f = HistoryFilter()
        f.folder = "/Users/a/Downloads"
        XCTAssertTrue(f.matches(item, now: now))
        f.folder = "/Users/a/Down"
        XCTAssertFalse(f.matches(item, now: now)) // フォルダ名の途中では当たらない
        let choices = HistoryFilter.folderChoices([item], home: "/Users/a")
        XCTAssertEqual(choices.first, "/Users/a/Downloads")
    }

    func testSensitiveLinks() {
        func s(_ u: String) -> Bool { LinkPolicy.isSensitive(URL(string: u)!) }
        XCTAssertFalse(s("https://example.com/articles/1"))
        XCTAssertTrue(s("https://example.com/reset-password?x=1"))
        XCTAssertTrue(s("https://example.com/a?token=abc"))
        XCTAssertTrue(s("https://example.com/cb#access_token=abc"))
        XCTAssertTrue(s("http://localhost:3000/"))
        XCTAssertTrue(s("http://192.168.0.10/"))
        XCTAssertTrue(s("http://10.1.2.3/"))
        XCTAssertTrue(s("http://printer.local/"))
        XCTAssertTrue(s("http://intranet/"))
        XCTAssertFalse(s("http://172.32.0.1/"))
        // 略した形・8 進・16 進・10 進 1 つ・IPv6 で書いた IP アドレス
        XCTAssertTrue(s("http://127.1/"))
        XCTAssertTrue(s("http://2130706433/"))
        XCTAssertTrue(s("http://0x7f.0.0.1/"))
        XCTAssertTrue(s("http://0177.0.0.1/"))
        XCTAssertTrue(s("http://[::ffff:127.0.0.1]/"))
        XCTAssertFalse(s("https://v1.example.com/"))
        // 鍵らしい名前の引数
        XCTAssertTrue(s("https://example.com/a?api_key=abc"))
        XCTAssertTrue(s("https://example.com/a?apikey=abc"))
        XCTAssertTrue(s("https://example.com/a?access_key=abc"))
        XCTAssertTrue(s("https://example.com/a?client_secret=abc"))
        XCTAssertFalse(s("https://example.com/a?page=2&q=key"))
        XCTAssertFalse(LinkPolicy.mayFetchAutomatically(URL(string: "https://example.com")!, mode: .onDemand))
        XCTAssertTrue(LinkPolicy.mayFetchAutomatically(URL(string: "https://example.com")!, mode: .automatic))
    }

    /// 文字参照は 1 回だけ戻す（&amp;lt; は &lt; のまま）
    func testDecodeEntitiesOnce() {
        XCTAssertEqual(PageInfo.decodeEntities("&amp;lt;b&amp;gt;"), "&lt;b&gt;")
        XCTAssertEqual(PageInfo.decodeEntities("A &amp; B &lt;C&gt; &quot;D&quot; &#39;E&#39; &#12354;&#x3042;"), "A & B <C> \"D\" 'E' ああ")
        XCTAssertEqual(PageInfo.decodeEntities("&amp;#12354;"), "&#12354;")
        XCTAssertEqual(PageInfo.decodeEntities("&unknown; &#xZZ; &"), "&unknown; &#xZZ; &")
    }

    func testPageInfoParse() {
        let html = """
        <html><head><meta charset="utf-8"><title>  ふつうの
          題 &amp; 名前 </title>
        <meta name="description" content="説明&#12354;です">
        <link rel="icon" href="/img/fav.png">
        </head><body><title>本文の題</title></body></html>
        """
        let info = PageInfo.parse(html: html, baseURL: URL(string: "https://example.com/a/b")!)
        XCTAssertEqual(info.title, "ふつうの 題 & 名前")
        XCTAssertEqual(info.summary, "説明あです")
        XCTAssertEqual(info.iconURL?.absoluteString, "https://example.com/img/fav.png")
    }

    func testPageInfoPrefersOpenGraph() {
        let html = #"<head><title>t</title><meta content="OG 題" property="og:title"><meta property="og:description" content="OG 説明"></head>"#
        let info = PageInfo.parse(html: html, baseURL: URL(string: "https://example.com")!)
        XCTAssertEqual(info.title, "OG 題")
        XCTAssertEqual(info.summary, "OG 説明")
        XCTAssertEqual(info.iconURL?.absoluteString, "https://example.com/favicon.ico")
    }

    private func parse(_ html: String) -> PageInfo { PageInfo.parse(html: html, baseURL: URL(string: "https://example.com/a/")!) }

    /// 属性の順番、引用符、大文字、値の中の > と ' によらずに読む
    func testPageInfoAttributeForms() {
        XCTAssertEqual(parse(#"<META CONTENT='A > "B"' Property = "OG:Title">"#).title, #"A > "B""#)
        XCTAssertEqual(parse(#"<meta name="description" content="It's here"/>"#).summary, "It's here")
        XCTAssertEqual(parse("<meta name=description content=short>").summary, "short")
        XCTAssertEqual(parse(#"<link href="i.png" rel="shortcut icon">"#).iconURL?.absoluteString, "https://example.com/a/i.png")
        XCTAssertEqual(parse(#"<link rel="stylesheet" href="a.css"><link rel="apple-touch-icon" href="t.png">"#).iconURL?.absoluteString, "https://example.com/a/t.png")
        // 空の値は飛ばし、次の候補を使う
        let info = parse(#"<title>題</title><meta property="og:title" content=" "><meta property="og:description" content=""><meta name="description" content="説明">"#)
        XCTAssertEqual(info.title, "題")
        XCTAssertEqual(info.summary, "説明")
        XCTAssertNil(parse("<title></title>").title)
        XCTAssertNil(parse("").title)
    }

    /// コメントとスクリプトの中、本文のタグは拾わない
    func testPageInfoIgnoresTagsOutsideHead() {
        XCTAssertEqual(parse(#"<!-- <title>古い題</title> --><script>var a = "<title>違う</title>"</script><title>題</title>"#).title, "題")
        XCTAssertNil(parse("<head></head><title>本文</title>").title)
        XCTAssertNil(parse("<html><body><svg><title>図の題</title></svg>").title)
    }

    /// 閉じていないタグを並べたページでも、長さに見合った時間で終わる（正規表現では、100KB で 7 秒かかっていた）
    func testPageInfoParsesHostileHTMLQuickly() {
        let start = Date()
        for piece in ["<title", "<title>", "<meta ", "<meta content=\"", "<meta property=\"og:title\" ", "<link ", "<link rel=\"icon\" ", "<!--", "<script>", "<", "</", "&#"] {
            _ = parse(String(repeating: piece, count: 300_000 / piece.utf8.count))
            _ = parse("<title>" + String(repeating: piece, count: 300_000 / piece.utf8.count) + "</title></head>")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 15)
    }

    /// 末尾に点を付けた書き方でも、手元や社内のアドレスとして扱う
    func testTrailingDotHostIsSensitive() {
        for u in ["http://localhost./", "http://printer.local./", "http://127.0.0.1./", "http://192.168.0.1./", "http://wiki./"] {
            XCTAssertTrue(LinkPolicy.isSensitive(URL(string: u)!), u)
        }
        XCTAssertFalse(LinkPolicy.isSensitive(URL(string: "https://example.com./news")!))
    }

    /// フォルダタブの検索。サブフォルダ付きの名前にも、履歴と同じ決まりで当たる
    func testMatchesFileNames() {
        let name = "案件A/ガイド 見積書_v3.PDF"
        for query in ["見積 案件a", "がいど", "ｶﾞｲﾄﾞ", "pdf　V3", "案件A/ガイド"] {
            XCTAssertTrue(HistoryStore.matches(name, query: query), query)
            // Finder で付けた名前には、濁点が分かれた形のものがある
            XCTAssertTrue(HistoryStore.matches(name.decomposedStringWithCanonicalMapping, query: query), "\(query)（分かれた形）")
        }
        XCTAssertFalse(HistoryStore.matches(name, query: "見積 請求"))
    }

    func testPageTitleIsSearchableAndDecodes() throws {
        var item = text("https://example.com")
        item.pageTitle = "例のページ"
        XCTAssertTrue(HistoryStore.matches(item.searchableText, query: "例の"))
        let back = try JSONDecoder().decode(ClipItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(back.pageTitle, "例のページ")
    }

    func testTextSizes() {
        XCTAssertLessThan(PanelTextSize.small.titleSize, PanelTextSize.medium.titleSize)
        XCTAssertLessThan(PanelTextSize.medium.rowHeight, PanelTextSize.large.rowHeight)
        XCTAssertGreaterThanOrEqual(PanelTextSize.small.detailSize, 10)
    }

    func testAppChoices() {
        func item(_ id: String?, _ name: String?) -> ClipItem { .text(UUID().uuidString, sourceBundleID: id, sourceAppName: name) }
        let items = [item("b", "Bear"), item("a", "Apple"), item("b", "Bear"), item(nil, nil), item("c", nil), item("a", "Apple"), item("z", "Zebra")]
        let choices = HistoryFilter.appChoices(items)
        // 多い順、同じ数なら名前の順（文字コードの順なので、大文字が小文字より先）。
        // 名前がなければ ID を名前に使う。出所の分からないものは出さない
        XCTAssertEqual(choices.map(\.id), ["a", "b", "z", "c"])
        XCTAssertEqual(choices.map(\.name), ["Apple", "Bear", "Zebra", "c"])
        XCTAssertEqual(HistoryFilter.appChoices(items, limit: 1).map(\.id), ["a"])
    }

    func testDecodeHTMLUsesResponseEncodingFirst() {
        let text = "<title>日本語</title>"
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .utf8)!, encodingName: "utf-8"), text)
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .shiftJIS)!, encodingName: "Shift_JIS"), text)
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .japaneseEUC)!, encodingName: "euc-jp"), text)
        // 知らない名前と、指定と違う中身は、ほかの手がかりで読む
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .utf8)!, encodingName: "no-such-charset"), text)
        XCTAssertEqual(PageInfo.decodeHTML(text.data(using: .utf8)!, encodingName: "us-ascii"), text)
    }

    func testDecodeHTMLWithoutResponseEncoding() {
        let sjis = "<meta charset=\"Shift_JIS\"><title>日本語</title>"
        XCTAssertEqual(PageInfo.decodeHTML(sjis.data(using: .shiftJIS)!, encodingName: nil), sjis)
        let euc = "<meta charset=\"EUC-JP\"><title>日本語</title>"
        XCTAssertEqual(PageInfo.decodeHTML(euc.data(using: .japaneseEUC)!, encodingName: nil), euc)
        // 印がなく UTF-8 で読めないものは Shift_JIS とみなす
        let bare = "<title>日本語</title>"
        XCTAssertEqual(PageInfo.decodeHTML(bare.data(using: .shiftJIS)!, encodingName: nil), bare)
        XCTAssertEqual(PageInfo.decodeHTML(Data(), encodingName: nil), "")
    }

    func testDecodeHTMLDropsCutOffCharacter() {
        // 読み込みの上限で、最後の文字の途中で切れたもの
        let full = "<title>日本語".data(using: .utf8)!
        XCTAssertEqual(PageInfo.decodeHTML(full.dropLast(1), encodingName: nil), "<title>日本")
        XCTAssertEqual(PageInfo.decodeHTML(full.dropLast(2), encodingName: nil), "<title>日本")
    }
}

/// パネルを出したまま設定を変えたとき、出し直すか（SPEC 4.3）
final class PanelDisplaySettingsTests: XCTestCase {
    func testChangesOnlyWithSettingsShownInPanel() {
        let base = AppSettings()
        func changed(_ change: (inout AppSettings) -> Void) -> Bool {
            var s = base
            change(&s)
            XCTAssertNotEqual(s, base, "設定が変わっていない")
            return PanelDisplaySettings(s) != PanelDisplaySettings(base)
        }
        XCTAssertTrue(changed { $0.shiftReturn = .pasteAndDelete })
        XCTAssertTrue(changed { $0.optionReturn = .none })
        XCTAssertTrue(changed { $0.alwaysPlainText.toggle() })
        XCTAssertTrue(changed { $0.autoPaste.toggle() })
        XCTAssertTrue(changed { $0.colorSwatches.toggle() })
        XCTAssertTrue(changed { $0.bareHexColors.toggle() })
        XCTAssertTrue(changed { $0.cssColorNames.toggle() })
        XCTAssertTrue(changed { $0.listExcerptLength += 1 })
        XCTAssertTrue(changed { $0.sortOrder = .copied })
        XCTAssertTrue(changed { $0.separator = .comma })
        XCTAssertTrue(changed { s in s.linkPreview = LinkPreviewMode.allCases.first { $0 != s.linkPreview }! })
        // パネル自身の操作で変わるものと、パネルに出ないもの
        XCTAssertFalse(changed { $0.lastTab = "x" })
        XCTAssertFalse(changed { $0.imageTabGrid.toggle() })
        XCTAssertFalse(changed { $0.launchAtLogin.toggle() })
    }

    /// フォルダのファイルは履歴の項目ではないので、「貼って消す」を案内しない（SPEC 5.7）
    func testReturnActionsForFolderFiles() {
        XCTAssertEqual(ReturnAction.allCases.filter(\.appliesToFolderFiles), [.plain, .sequence])
    }
}
