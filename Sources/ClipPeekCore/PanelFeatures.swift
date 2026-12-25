import Foundation

// MARK: - 絞り込み（SPEC 5.6）

/// パネルの一覧を絞り込む条件。どれも「すべて」のときは絞り込まない
public struct HistoryFilter: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case any = "すべて"
        case url = "URL"
        case color = "カラーコード"
        case plain = "URL・カラーコード以外"
    }

    public enum Period: String, CaseIterable, Sendable {
        case any = "すべて"
        case today = "今日"
        case week = "過去 7 日"
        case month = "過去 30 日"
    }

    public enum Length: String, CaseIterable, Sendable {
        case any = "すべて"
        case short = "短いもの（100 文字まで）"
        case long = "長いもの（1,000 文字以上）"
    }

    public var kind: Kind = .any
    /// コピー元のアプリ（バンドル ID）
    public var app: String?
    /// 保存場所のフォルダ（ファイル項目。このフォルダの中にあるものだけ）
    public var folder: String?
    public var period: Period = .any
    public var length: Length = .any

    public init() {}

    public var isActive: Bool { self != HistoryFilter() }

    public func matches(_ item: ClipItem, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        if let app, item.sourceBundleID != app { return false }
        switch period {
        case .any: break
        case .today: if item.createdAt < calendar.startOfDay(for: now) { return false }
        case .week: if now.timeIntervalSince(item.createdAt) > 7 * 86400 { return false }
        case .month: if now.timeIntervalSince(item.createdAt) > 30 * 86400 { return false }
        }
        if kind != .any || length != .any {
            guard item.kind == .text, let text = item.text else { return false }
            switch kind {
            case .any: break
            case .url: guard case .url = TextClassifier.classify(text) else { return false }
            case .color: guard case .color = TextClassifier.classify(text) else { return false }
            case .plain: guard case .plain = TextClassifier.classify(text) else { return false }
            }
            switch length {
            case .any: break
            case .short: if text.count > 100 { return false }
            case .long: if text.count < 1000 { return false }
            }
        }
        if let folder {
            let prefix = folder.hasSuffix("/") ? folder : folder + "/"
            guard let files = item.files, files.contains(where: {
                $0.originalPath.hasPrefix(prefix) || $0.effectivePath.hasPrefix(prefix)
            }) else { return false }
        }
        return true
    }

    /// 選べる保存場所のフォルダ。よく使う場所（ダウンロード・デスクトップ・書類）と、
    /// 履歴のファイルが多い順に、それ以外のフォルダを並べる
    public static func folderChoices(_ items: [ClipItem], home: String = NSHomeDirectory(), limit: Int = 8) -> [String] {
        var counts: [String: Int] = [:]
        for item in items where item.kind == .file {
            for f in item.files ?? [] {
                let dir = (f.effectivePath as NSString).deletingLastPathComponent
                counts[dir, default: 0] += 1
            }
        }
        let common = ["Downloads", "Desktop", "Documents"].map { (home as NSString).appendingPathComponent($0) }
        var out = common.filter { c in counts.keys.contains { $0 == c || $0.hasPrefix(c + "/") } }
        let rest = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map(\.key).filter { k in !out.contains { k == $0 || k.hasPrefix($0 + "/") } }
        out += rest.prefix(max(0, limit - out.count))
        return out
    }

    /// 選べるコピー元のアプリ（履歴に多い順。同じ数なら名前の順）
    public static func appChoices(_ items: [ClipItem], limit: Int = 20) -> [(id: String, name: String)] {
        var counts: [String: (name: String, count: Int)] = [:]
        for item in items {
            guard let id = item.sourceBundleID else { continue }
            let name = item.sourceAppName ?? id
            counts[id] = (name, (counts[id]?.count ?? 0) + 1)
        }
        return counts.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.value.name < $1.value.name }
            .prefix(limit).map { ($0.key, $0.value.name) }
    }
}

// MARK: - パネルの文字の大きさ（SPEC 11.1）

public enum PanelTextSize: String, Codable, CaseIterable, Sendable {
    case small = "小"
    case medium = "中"
    case large = "大"

    /// 一覧の題の文字の大きさ（ポイント）
    public var titleSize: Double {
        switch self {
        case .small: return 12
        case .medium: return 13
        case .large: return 15.5
        }
    }

    /// 小さい文字（日時・パス・プレビューの情報）
    public var detailSize: Double { max(10, (titleSize * 0.81 * 2).rounded() / 2) }

    /// エディタの本文の文字の大きさ
    public var editorSize: Double {
        switch self {
        case .small: return 12.5
        case .medium: return 14
        case .large: return 16.5
        }
    }

    /// 1 行の高さ（文字だけの行）
    public var rowHeight: Double { (titleSize * 2.6).rounded() }
}

// MARK: - URL のページ情報（SPEC 5.3）

public enum LinkPreviewMode: String, Codable, CaseIterable, Sendable {
    case onDemand = "プレビューで押したときだけ"
    case automatic = "プレビューを表示したときに自動で"
    case off = "取得しない"
}

public enum LinkPolicy {
    /// 自動では取りに行かない URL か。
    /// 1 回しか使えないリンク（ログイン、パスワードの再設定、招待、確認）や、社内・手元のサーバーには、押したときだけアクセスする
    public static func isSensitive(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return true }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".lan")
            || host.hasSuffix(".corp") || host.hasSuffix(".home.arpa") || !host.contains(".") {
            return true
        }
        if isPrivateAddress(host) || isIPLiteral(host) { return true }
        let lowerPath = url.path.lowercased()
        let pathWords = ["login", "signin", "sign-in", "logout", "reset", "password", "invite", "invitation",
                         "verify", "verification", "confirm", "activate", "magic", "unsubscribe", "oauth", "auth", "callback"]
        if pathWords.contains(where: { lowerPath.contains($0) }) { return true }
        let queryWords = ["token", "code", "signature", "sig", "key", "secret", "auth", "otp", "session", "nonce",
                          "x-amz-signature", "x-goog-signature", "access_token", "id_token", "state"]
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if items.contains(where: { item in isSecretName(item.name.lowercased(), exact: queryWords) }) { return true }
        // フラグメントに鍵を入れるもの（#access_token=…）
        if let frag = url.fragment?.lowercased(), queryWords.contains(where: { frag.contains($0 + "=") }) { return true }
        return false
    }

    /// 引数の名前が鍵らしいか（api_key、apikey、access_key、client_secret、password など、名前の一部に含むものも）
    static func isSecretName(_ name: String, exact: [String]) -> Bool {
        if exact.contains(name) { return true }
        let parts = ["token", "secret", "password", "passwd", "signature", "apikey", "api_key", "api-key", "credential"]
        return parts.contains { name.contains($0) } || name.hasSuffix("key") || name.hasSuffix("_key")
    }

    /// IP アドレスを、普通の形（10 進の 4 つ組）以外で書いたホストか。
    /// IPv6（::ffff:127.0.0.1 のように IPv4 を中に書けるもの）や、127.1・2130706433・0x7f.0.0.1・0177.0.0.1 のような形は、
    /// どこを指すかを見た目で判断しにくく、手元のアドレスを隠せるので、自動では取りに行かない
    static func isIPLiteral(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h.contains(":") { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        guard let last = parts.last, !last.isEmpty, last.allSatisfy(\.isASCII),
              last.allSatisfy(\.isNumber) || last.lowercased().hasPrefix("0x") else { return false }
        // 普通の形（先頭に 0 のない 0〜255 が 4 つ）は、isPrivateAddress で判断する
        let canonical = parts.count == 4 && parts.allSatisfy { p in
            !p.isEmpty && p.allSatisfy(\.isNumber) && (p == "0" || !p.hasPrefix("0")) && (Int(p).map { $0 <= 255 } ?? false)
        }
        return !canonical
    }

    /// 自動で取りに行ってよいか
    public static func mayFetchAutomatically(_ url: URL, mode: LinkPreviewMode) -> Bool {
        mode == .automatic && !isSensitive(url)
    }

    /// プライベート IP・ループバック・リンクローカル
    static func isPrivateAddress(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h.contains(":") {
            // IPv6: ループバック、ユニークローカル（fc00::/7）、リンクローカル（fe80::/10）
            return h == "::1" || h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("fe8") || h.hasPrefix("fe9")
                || h.hasPrefix("fea") || h.hasPrefix("feb")
        }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (0, _): return true
        case (172, 16...31), (192, 168), (169, 254), (100, 64...127): return true
        default: return false
        }
    }
}

/// ページの題・説明・アイコンの場所
public struct PageInfo: Equatable, Sendable {
    public var title: String?
    public var summary: String?
    public var iconURL: URL?

    public init(title: String? = nil, summary: String? = nil, iconURL: URL? = nil) {
        self.title = title
        self.summary = summary
        self.iconURL = iconURL
    }

    /// ページの中身を文字にする。文字コードは、応答の指定（encodingName）→ HTML の meta → UTF-8 → Shift_JIS の順に試す
    public static func decodeHTML(_ data: Data, encodingName: String?) -> String {
        if let encodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: data, encoding: enc) { return s }
            }
        }
        let ascii = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
        if ascii.contains("shift_jis") || ascii.contains("sjis") || ascii.contains("x-sjis"),
           let s = String(data: data, encoding: .shiftJIS) { return s }
        if ascii.contains("euc-jp"), let s = String(data: data, encoding: .japaneseEUC) { return s }
        // 途中で切った最後の文字が欠けていても読めるよう、末尾を少し落として試す
        for cut in 0...3 where data.count > cut {
            if let s = String(data: data.dropLast(cut), encoding: .utf8) { return s }
        }
        return String(data: data, encoding: .shiftJIS) ?? String(decoding: data, as: UTF8.self)
    }

    /// HTML の先頭部分から、題（og:title → title）、説明（og:description → description）、アイコンを読む
    public static func parse(html: String, baseURL: URL) -> PageInfo {
        // 本文までは要らない。head の中だけを見る
        let head: String
        if let r = html.range(of: "</head>", options: .caseInsensitive) { head = String(html[..<r.lowerBound]) } else { head = String(html.prefix(200_000)) }
        func meta(_ names: [String]) -> String? {
            for name in names {
                for attr in ["property", "name"] {
                    let p1 = #"<meta[^>]*\#(attr)\s*=\s*["']\#(NSRegularExpression.escapedPattern(for: name))["'][^>]*content\s*=\s*["']([^"']*)["']"#
                    let p2 = #"<meta[^>]*content\s*=\s*["']([^"']*)["'][^>]*\#(attr)\s*=\s*["']\#(NSRegularExpression.escapedPattern(for: name))["']"#
                    for p in [p1, p2] {
                        if let v = firstGroup(p, in: head), !v.trimmingCharacters(in: .whitespaces).isEmpty { return v }
                    }
                }
            }
            return nil
        }
        var info = PageInfo()
        info.title = (meta(["og:title", "twitter:title"]) ?? firstGroup(#"<title[^>]*>([\s\S]*?)</title>"#, in: head))
            .map(clean)
        info.summary = meta(["og:description", "description", "twitter:description"]).map(clean)
        let icon = firstGroup(#"<link[^>]*rel\s*=\s*["'][^"']*(?:apple-touch-icon|icon)[^"']*["'][^>]*href\s*=\s*["']([^"']+)["']"#, in: head)
            ?? firstGroup(#"<link[^>]*href\s*=\s*["']([^"']+)["'][^>]*rel\s*=\s*["'][^"']*(?:apple-touch-icon|icon)[^"']*["']"#, in: head)
        if let icon, let u = URL(string: decodeEntities(icon), relativeTo: baseURL)?.absoluteURL, ["http", "https"].contains(u.scheme ?? "") {
            info.iconURL = u
        } else if let host = baseURL.host, let scheme = baseURL.scheme {
            info.iconURL = URL(string: "\(scheme)://\(host)/favicon.ico")
        }
        if info.title?.isEmpty == true { info.title = nil }
        if info.summary?.isEmpty == true { info.summary = nil }
        return info
    }

    private static func firstGroup(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// 空白をまとめ、文字参照を戻し、長すぎるものは切る
    static func clean(_ s: String) -> String {
        let collapsed = decodeEntities(s).components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return collapsed.count > 300 ? String(collapsed.prefix(300)) + "…" : collapsed
    }

    /// 文字参照を戻す。名前のもの（&amp; など）と数値のもの（&#12354; &#x3042;）を 1 回でまとめて置き換える
    /// （名前ごとに順に置き換えると、&amp;lt; が &lt; を経て < になるなど、二重に戻ってしまうため）
    static func decodeEntities(_ s: String) -> String {
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        guard let re = try? NSRegularExpression(pattern: #"&(?:#([xX]?)([0-9a-fA-F]+)|([a-zA-Z]+));"#) else { return s }
        let ns = s as NSString
        var result = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let whole = ns.substring(with: m.range)
            if m.range(at: 3).location != NSNotFound {
                result += named[ns.substring(with: m.range(at: 3)).lowercased()] ?? whole
            } else {
                let hex = !ns.substring(with: m.range(at: 1)).isEmpty
                let digits = ns.substring(with: m.range(at: 2))
                // 10 進のはずなのに 16 進の文字を含むものは、そのまま残す
                let num = hex ? UInt32(digits, radix: 16) : UInt32(digits, radix: 10)
                if let num, let scalar = Unicode.Scalar(num) { result += String(Character(scalar)) } else { result += whole }
            }
            last = m.range.location + m.range.length
        }
        return result + ns.substring(from: last)
    }
}
