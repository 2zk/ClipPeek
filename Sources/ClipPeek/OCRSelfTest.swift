#if DEBUG
import AppKit
import ClipPeekCore
import Vision

/// 開発時の確認用: 見本の文字を描いた画像を作り、読み取った文字と隠す候補を表示する
/// （.build/debug/ClipPeek --ocr-selftest 出力先.png [読み取る画像]）
enum OCRSelfTest {
    static func run(output: String, input: String?) {
        let cg: CGImage
        if let input, let data = FileManager.default.contents(atPath: input), let img = TextRecognizer.cgImage(data) {
            cg = img
        } else {
            cg = sample()
            let rep = NSBitmapImageRep(cgImage: cg)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
        }
        let start = Date()
        let observations = TextRecognizer.observations(cg, language: .auto)
        let lines = observations.compactMap { o in o.topCandidates(1).first.map { RecognizedLine(text: $0.string, rect: o.boundingBox) } }
        print("--- 読み取り（\(String(format: "%.2f", Date().timeIntervalSince(start))) 秒）---")
        print(OCRLayout.arrange(lines))
        print("--- 改行を取り除いたもの ---")
        print(OCRLayout.apply(OCRLayout.arrange(lines), lineBreaks: .join))
        print("--- 隠す候補 ---")
        for c in RedactionFinder.candidates(observations, imageSize: CGSize(width: cg.width, height: cg.height)) {
            print("\(c.kind.rawValue): \(c.text)  \(c.rect.integral)")
        }
    }

    private static func sample() -> CGImage {
        let size = NSSize(width: 900, height: 420)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let lines = [
            "お問い合わせありがとうございます。",
            "担当: 山田 太郎　メール: taro.yamada@example.co.jp",
            "電話 03-1234-5678 / 携帯 090-1234-5678",
            "",
            "Please visit https://example.com/support for details.",
            "def main(): print(\"hello\")",
        ]
        var y: CGFloat = size.height - 60
        for l in lines {
            (l as NSString).draw(at: NSPoint(x: 30, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black])
            y -= l.isEmpty ? 30 : 52
        }
        img.unlockFocus()
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
}
#endif
