import AppKit
import ClipPeekCore
import Vision

// MARK: - 画像の文字の読み取り（SPEC 8.4）。読み取りは Mac の中だけで行う

nonisolated enum TextRecognizer {
    /// 文字を読み取る。重いので、メインの処理から呼ばない
    static func observations(_ image: CGImage, language: OCRLanguage) -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = language.recognitionLanguages
        request.automaticallyDetectsLanguage = language.detectsLanguage
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch {
            NSLog("ClipPeek: 文字の読み取りに失敗 \(error)")
            return []
        }
        return request.results ?? []
    }

    /// 見た目どおりの順に並べたテキスト（改行は残す）
    static func text(_ image: CGImage, language: OCRLanguage) -> String {
        let lines = observations(image, language: language).compactMap { o -> RecognizedLine? in
            guard let c = o.topCandidates(1).first else { return nil }
            return RecognizedLine(text: c.string, rect: o.boundingBox)
        }
        return OCRLayout.arrange(lines)
    }

    static func cgImage(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// 裏で読み取り、メインで結果を返す
    @MainActor static func readAsync(_ image: CGImage, completion: @escaping @MainActor (String) -> Void) {
        let language = AppModel.shared.settings.screenshot.ocrLanguage
        DispatchQueue.global(qos: .userInitiated).async {
            let text = Self.text(image, language: language)
            DispatchQueue.main.async { completion(text) }
        }
    }
}

// MARK: - 読み取った文字をコピーする（画面の文字読み取り、画像の「文字をコピー」）

enum TextCopy {
    /// 設定の改行の扱いでコピーし、知らせる。改行を残したときは「改行を取り除いてコピー」を選べるようにする（SPEC 8.4）。
    /// 知らせは macOS の通知ではなく画面上の表示で出す（通知の許可を求めずに、すぐ押せるように）
    static func copy(_ raw: String, source: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            HUD.shared.show(L("文字が見つかりませんでした", "No text found"))
            return
        }
        let lineBreaks = AppModel.shared.settings.screenshot.ocrLineBreaks
        let first = OCRLayout.apply(text, lineBreaks: lineBreaks)
        write(first)
        let count = first.count
        if lineBreaks == .keep, text.contains("\n") {
            HUD.shared.show(L("\(source)の文字をコピーしました（\(count) 文字）", "Copied text (\(count) characters)"), actionTitle: L("改行を取り除いてコピー", "Copy without line breaks"), duration: 6) {
                write(TextTransforms.joinLines(text))
                HUD.shared.show(L("改行を取り除いてコピーしました", "Copied without line breaks"))
            }
        } else {
            HUD.shared.show(L("\(source)の文字をコピーしました（\(count) 文字）", "Copied text (\(count) characters)"))
        }
    }

    /// クリップボードに入れ、テキストタブの履歴にも残す（SPEC 8.4）
    private static func write(_ s: String) {
        AppModel.shared.copyAndRecord(s, source: ClipItem.textRecognitionSourceName)
    }
}

// MARK: - 画像タブの文字検索のための読み取り（SPEC 5.6）

/// 履歴の画像を裏で 1 枚ずつ読み、写っている文字を項目に持たせる（暗号化した履歴と一緒に保存する）
final class OCRIndexer {
    static let shared = OCRIndexer()
    private var running = false
    /// 画像を読めなかった項目（何度も試さない。「文字をコピー」ではその場で読み直す）
    private var failed: Set<UUID> = []
    private var scanWork: DispatchWorkItem?
    private let queue = DispatchQueue(label: "ClipPeek.ocr", qos: .utility)

    func start() {
        NotificationCenter.default.observeOnMain(.historyChanged) { [weak self] _ in self?.scheduleScan() }
        NotificationCenter.default.observeOnMain(.fileImageSaved) { [weak self] _ in self?.scheduleScan() }
        // 起動の直後は、ほかの処理を先にする
        scheduleScan(after: 5)
    }

    private func scheduleScan(after delay: TimeInterval = 1.5) {
        scanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.next() }
        scanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// まだ読んでいない画像を 1 枚読む。終わったら次へ
    private func next() {
        guard !running else { return }
        let model = AppModel.shared
        guard let item = model.history.items.first(where: { $0.imageBlobID != nil && $0.ocrText == nil && !failed.contains($0.id) }),
              let blob = item.imageBlobID else { return }
        running = true
        let language = model.settings.screenshot.ocrLanguage
        let store = model.store
        queue.async { [weak self] in
            // 読めなかったときは nil（「文字がなかった」とは記録しない）
            let text: String? = {
                guard let data = store?.readBlob(id: blob), let cg = TextRecognizer.cgImage(data) else { return nil }
                return TextRecognizer.text(cg, language: language)
            }()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let text { model.setOCRText(item.id, text, blob: blob) } else { self.failed.insert(item.id) }
                self.running = false
                self.next()
            }
        }
    }
}

// MARK: - 隠す候補を探す（SPEC 9.1）

enum RedactionFinder {
    nonisolated struct Candidate: Sendable {
        let kind: RedactionDetector.Kind
        let text: String
        /// 画像の px（左上原点）
        let rect: CGRect
    }

    /// 読み取った文字の中から候補を探し、画像の中の位置を求める
    nonisolated static func candidates(_ observations: [VNRecognizedTextObservation], imageSize: CGSize) -> [Candidate] {
        var out: [Candidate] = []
        let w = imageSize.width, h = imageSize.height
        for o in observations {
            guard let c = o.topCandidates(1).first else { continue }
            for m in RedactionDetector.matches(in: c.string) {
                // 文字の一部の位置が取れなければ、行全体を候補にする（隠し残しを出さないため）
                let box = (try? c.boundingBox(for: m.range))?.boundingBox ?? o.boundingBox
                let r = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
                // 文字の端が残らないよう、高さの 15% ずつ広げる
                let pad = max(2, r.height * 0.15)
                let padded = r.insetBy(dx: -pad, dy: -pad).intersection(CGRect(origin: .zero, size: imageSize)).integral
                out.append(Candidate(kind: m.kind, text: m.text, rect: padded))
            }
        }
        return out
    }

    /// 裏で探し、メインで結果を返す
    static func findAsync(_ image: CGImage, completion: @escaping @MainActor ([Candidate]) -> Void) {
        let language = AppModel.shared.settings.screenshot.ocrLanguage
        DispatchQueue.global(qos: .userInitiated).async {
            let obs = TextRecognizer.observations(image, language: language)
            let found = candidates(obs, imageSize: CGSize(width: image.width, height: image.height))
            DispatchQueue.main.async { completion(found) }
        }
    }
}
