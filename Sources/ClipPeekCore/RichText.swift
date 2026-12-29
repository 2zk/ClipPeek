import AppKit

/// リッチテキスト・HTML と Markdown の変換（SPEC 4.6「開き方」、5.7）。
public enum RichText {
    public static func attributed(rtf: Data?, html: String?) -> NSAttributedString? {
        if let rtf, let a = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            return a
        }
        if let html, let data = sanitizeHTML(html).data(using: .utf8),
           let a = try? NSAttributedString(data: data, options: [
               .documentType: NSAttributedString.DocumentType.html,
               .characterEncoding: String.Encoding.utf8.rawValue,
           ], documentAttributes: nil) {
            return a
        }
        return nil
    }

    /// 取り込むときに外部へ通信しないよう、外部を参照するタグと url(...) を取り除く（SPEC 10 章）
    public static func sanitizeHTML(_ html: String) -> String {
        var s = html
        let patterns = [
            #"(?is)<(script|style|iframe|object|video|audio|picture|svg)\b.*?</\1\s*>"#,
            #"(?i)<(img|link|meta|base|source|embed|input|track|iframe|object|video|audio)\b[^>]*>"#,
            #"(?i)url\s*\([^)]*\)"#,
            #"(?i)\s(src|srcset|background|poster|data)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#,
        ]
        for p in patterns {
            s = s.replacingOccurrences(of: p, with: "", options: .regularExpression)
        }
        return s
    }

    private struct Style: Equatable {
        var bold = false
        var italic = false
        var strike = false
        var link: String?
    }

    /// 見出し、箇条書き、太字、斜体、取り消し線、リンクを Markdown にする。
    /// それ以外の書式（色や大きさなど）を外したときは lostFormatting が true になる。
    public static func markdown(from attr: NSAttributedString) -> (text: String, lostFormatting: Bool) {
        let ns = attr.string as NSString
        var lost = false
        let baseSize = mostCommonFontSize(attr)
        var lines: [String] = []
        var counters: [Int: Int] = [:]

        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, pRange, _, _ in
            if pRange.length == 0 { lines.append(""); counters = [:]; return }
            let para = attr.attributedSubstring(from: pRange)
            let pstyle = para.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            var prefix = ""
            var body = para
            if let lists = pstyle?.textLists, let list = lists.last {
                let level = lists.count - 1
                counters = counters.filter { $0.key <= level }
                // AppKit は「\t•\t」のような記号を本文に入れるので取り除く
                let s = para.string
                if let r = s.range(of: #"^\t?[^\t\n]{0,8}\t"#, options: .regularExpression) {
                    body = para.attributedSubstring(from: NSRange(r.upperBound..<s.endIndex, in: s))
                }
                let indent = String(repeating: "  ", count: level)
                if list.markerFormat.rawValue.contains("decimal") {
                    let n = (counters[level] ?? 0) + 1
                    counters[level] = n
                    prefix = indent + "\(n). "
                } else {
                    prefix = indent + "- "
                }
            } else {
                counters = [:]
                let maxSize = maxFontSize(para)
                if baseSize > 0 {
                    let ratio = maxSize / baseSize
                    // HTML の標準の見出しは、本文の 2 倍・1.5 倍・1.17 倍
                    if ratio >= 1.75 { prefix = "# " }
                    else if ratio >= 1.25 { prefix = "## " }
                    else if ratio >= 1.1 { prefix = "### " }
                }
            }
            let (inline, l) = inlineMarkdown(body, headingPrefix: !prefix.isEmpty && prefix.hasPrefix("#"), baseSize: baseSize)
            if l { lost = true }
            lines.append(prefix + inline)
        }
        // 末尾の余計な空行は落とす
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return (lines.joined(separator: "\n"), lost)
    }

    private static func inlineMarkdown(_ para: NSAttributedString, headingPrefix: Bool, baseSize: CGFloat) -> (String, Bool) {
        var lost = false
        var segments: [(String, Style)] = []
        let full = NSRange(location: 0, length: para.length)
        para.enumerateAttributes(in: full) { attrs, range, _ in
            var st = Style()
            if let font = attrs[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                st.bold = traits.contains(.bold) && !headingPrefix
                st.italic = traits.contains(.italic)
                if !headingPrefix, baseSize > 0, abs(font.pointSize - baseSize) > 1.5 { lost = true }
            }
            if let s = attrs[.strikethroughStyle] as? Int, s != 0 { st.strike = true }
            if let link = attrs[.link] {
                st.link = (link as? URL)?.absoluteString ?? (link as? String)
            } else if let u = attrs[.underlineStyle] as? Int, u != 0 {
                lost = true
            }
            if let color = attrs[.foregroundColor] as? NSColor, !isPlainTextColor(color) { lost = true }
            if let bg = attrs[.backgroundColor] as? NSColor, (bg.usingColorSpace(.sRGB)?.alphaComponent ?? 0) > 0.05 { lost = true }
            var text = (para.string as NSString).substring(with: range)
            text = text.replacingOccurrences(of: "\u{2028}", with: "\n")
            if let last = segments.last, last.1 == st {
                segments[segments.count - 1].0 += text
            } else {
                segments.append((text, st))
            }
        }
        var out = ""
        for (text, st) in segments {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || st == Style() { out += text; continue }
            let lead = String(text.prefix { $0 == " " })
            let trail = String(String(text.reversed()).prefix { $0 == " " })
            var t = trimmed
            if st.strike { t = "~~\(t)~~" }
            if st.italic { t = "*\(t)*" }
            if st.bold { t = "**\(t)**" }
            if let link = st.link { t = link == trimmed ? link : "[\(t)](\(link))" }
            out += lead + t + trail
        }
        return (out, lost)
    }

    private static func isPlainTextColor(_ c: NSColor) -> Bool {
        guard let rgb = c.usingColorSpace(.sRGB) else { return true }
        let maxC = max(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
        let minC = min(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
        // 黒〜濃い灰色、または白（ダークモードの文字）なら普通の文字色とみなす
        return (maxC < 0.35 && maxC - minC < 0.1) || minC > 0.9
    }

    private static func mostCommonFontSize(_ attr: NSAttributedString) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length)) { v, r, _ in
            if let f = v as? NSFont { counts[f.pointSize.rounded(), default: 0] += r.length }
        }
        return counts.max { $0.value < $1.value }?.key ?? 0
    }

    private static func maxFontSize(_ attr: NSAttributedString) -> CGFloat {
        var m: CGFloat = 0
        attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length)) { v, r, _ in
            let s = (attr.string as NSString).substring(with: r)
            if let f = v as? NSFont, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { m = max(m, f.pointSize) }
        }
        return m
    }

    /// 書式付きで貼るための RTF。HTML から作る（メインスレッドで呼ぶこと）。
    public static func rtf(fromHTML html: String) -> Data? {
        guard let data = html.data(using: .utf8),
              let attr = try? NSAttributedString(data: data, options: [
                  .documentType: NSAttributedString.DocumentType.html,
                  .characterEncoding: String.Encoding.utf8.rawValue,
              ], documentAttributes: nil) else { return nil }
        return try? attr.data(from: NSRange(location: 0, length: attr.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    /// 書式を外したテキスト
    public static func plainText(rtf: Data?, html: String?) -> String? {
        attributed(rtf: rtf, html: html)?.string
    }
}
