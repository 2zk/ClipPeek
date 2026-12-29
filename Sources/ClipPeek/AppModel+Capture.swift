import AppKit
import ClipPeekCore

/// コピーされた画像を、裏で PNG に変換する 1 件分の仕事。記録してよいかは PendingCaptures が決める
nonisolated final class CaptureJob: @unchecked Sendable {
    let id: UUID
    /// 変換した結果。変換の列で書き、終わった後にメインスレッドで読む
    var result: (item: ClipItem, png: Data)?

    init(id: UUID) { self.id = id }
}

// MARK: - 取り込み（クリップボードの変化を履歴に記録する。SPEC 5.1）

extension AppModel {
    /// クリップボードが変わったときに呼ぶ。まだ中身がなければ、何もせずに false を返す。waited は、中身を待った秒数
    func capture(from pb: NSPasteboard, changeCount: Int, waited: TimeInterval) -> Bool {
        let types = (pb.types ?? []).map(\.rawValue)
        if ClearedContentWatch.isEmpty(types: types, string: types.isEmpty ? nil : pb.string(forType: .string)) { return false }
        capture(from: pb, types: types, changeCount: changeCount, waited: waited)
        return true
    }

    /// ほかのアプリがクリップボードを空にした: 直前に記録したばかりの内容なら、履歴からも消す。
    /// 記録したばかりかは、中身を待つ前の、空になった時点で判断する
    func clipboardCleared(waited: TimeInterval) {
        if let id = clearWatch.cleared(now: Date().addingTimeInterval(-waited)), settings.removeClearedContent { removeClearedItem(id) }
        // 変換中でまだ履歴にない画像も、記録しない
        pendingCaptures.clipboardCleared(removes: settings.removeClearedContent)
    }

    private func capture(from pb: NSPasteboard, types: [String], changeCount: Int, waited: TimeInterval) {
        clipboardMovedOn()
        capturingChange = changeCount
        defer { capturingChange = nil }
        // 変わったときだけ入れ直す（入れ直すと、メニューバーのアイコンなどを描き直す）
        var nextPause = pause
        let paused = nextPause.stopsCapture()
        if nextPause != pause { pause = nextPause }
        if paused {
            noteSkipped(.paused)
            return
        }
        if let reason = PrivacyFilter.check(types: types, skipConcealed: settings.skipConcealed, skipTransient: settings.skipTransient, recordRemote: settings.recordUniversalClipboard) {
            noteSkipped(reason)
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        // 見張りは 0.3 秒ごとなので、コピーしてすぐ別のアプリに切り替えると、手前のアプリだけでは見落とす。
        // 直前（1 秒以内。中身を待ったときは、その分だけ前から）まで手前にあったアプリも含めて確かめる
        if !FocusTracker.shared.recentBundleIDs(within: 1 + waited).isDisjoint(with: settings.excludedBundleIDs) {
            noteSkipped(.excludedApp)
            return
        }
        let appName = front?.localizedName
        let bundleID = front?.bundleIdentifier

        // ファイル
        // 件数が多いと、書かれた直後の 1〜2 ミリ秒だけ、一部のファイルしか見えないことがある（300 件で実測）。
        // 履歴だけ欠けないよう、少し待ってから一覧を読む
        let recordsFiles = settings.recordFiles && types.contains(CaptureRules.fileURLType)
        if recordsFiles { usleep(10_000) }
        if recordsFiles,
           let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let item = ClipItem.files(paths: urls.map(\.path), sourceBundleID: bundleID, sourceAppName: appName)
            if skipByOncePause() { return }
            let id = add(item, imageData: nil, changeCount: changeCount)
            // 後で移動や名前の変更をされても追えるように、今の場所を覚える（SPEC 5.10）
            if let id { FileTracker.shared.remember(id) }
            // 元のファイルが消えても見られるよう、画像ファイルの中身をすぐに保存しておく（SPEC 5.10）。
            // ただし、読む許可を求められることのある場所は、コピーした瞬間には読まず、パネルで表示したときに読む
            if let id, let saved = history.item(id: id), let f = saved.files?.first,
               !ProtectedLocations.mayAskPermission(f.effectivePath, home: NSHomeDirectory()) {
                ensureFileImageSaved(saved)
            }
            return
        }

        let typeSet = Set(types)
        let imageType = CaptureRules.imageType(typeSet).map { NSPasteboard.PasteboardType($0) }
        let str = pb.string(forType: .string)

        // ファイルを記録しない設定のときは、ファイルの名前も文字として残さない（SPEC 5.1、5.10）
        if CaptureRules.isSkippedFile(types: typeSet, string: str, recordFiles: settings.recordFiles, recordImages: settings.recordImages) {
            return
        }
        if settings.recordImages, CaptureRules.prefersImage(types: typeSet, string: str), let imageType, let data = pb.data(forType: imageType) {
            captureImage(data, sourceBundleID: bundleID, appName: appName, changeCount: changeCount)
            return
        }
        // URL を記録しない設定のときは、URL だけのコピーを記録しない（SPEC 5.1、11.2）
        if CaptureRules.isSkippedURL(types: typeSet, string: str, recordURL: settings.recordURL, recordImages: settings.recordImages) {
            return
        }
        // PDF（プレビューなどで範囲をコピーしたもの）は、記録する設定のときだけ 1 ページ目を画像にして残す
        if CaptureRules.isPDFOnly(types: typeSet, string: str) {
            if settings.recordPDF, settings.recordImages, let pdf = pb.data(forType: .pdf), let png = Self.renderPDF(pdf) {
                captureImage(png, sourceBundleID: bundleID, appName: appName, changeCount: changeCount)
            }
            return
        }
        // テキスト
        let formatted = CaptureRules.hasFormatting(types: typeSet)
        var plain = CaptureRules.recordedText(string: str, url: formatted ? nil : pb.string(forType: .URL),
                                              recordPlainText: settings.recordPlainText, recordURL: settings.recordURL)
        var rtf = settings.recordRTF ? pb.data(forType: .rtf) : nil
        var html = settings.recordHTML ? pb.string(forType: .html) : nil
        if let r = rtf, r.count > 5_000_000 { rtf = nil }
        if let h = html, h.utf8.count > 5_000_000 { html = nil }
        if plain == nil, rtf != nil || html != nil { plain = RichText.plainText(rtf: rtf, html: html) }
        if let plain, !plain.isEmpty {
            if let reason = CaptureRules.textSkipReason(plain, maxLength: settings.maxTextLength, excludeSensitive: settings.excludeSensitivePatterns,
                                                        extraPatterns: PrivacyFilter.parsePatterns(settings.customSensitivePatterns)) {
                noteSkipped(reason)
                if reason == .pattern, settings.notifyPatternExclusion {
                    HUD.shared.show(L("秘密の情報に見える形だったので、履歴に記録しませんでした", "Not added to history because it looked like a secret"))
                }
                return
            }
            let item = ClipItem(kind: .text, sourceBundleID: bundleID, sourceAppName: appName, text: plain, contentHash: ClipItem.textHash(plain))
            if skipByOncePause() { return }
            let id = add(item, imageData: nil, rich: rtf != nil || html != nil ? RichContent(rtf: rtf, html: html) : nil, changeCount: changeCount)
            // 前にコピーした同じ文字に書式が付いていても、最後にコピーしたのは書式なしなので外す
            if let id, !formatted { removeRich(id) }
            return
        }
        if settings.recordImages, let imageType, let data = pb.data(forType: imageType) {
            captureImage(data, sourceBundleID: bundleID, appName: appName, changeCount: changeCount)
        }
    }

    /// クリップボードの内容が別のものに変わった。その前の内容は「直前の内容」ではなくなる
    func clipboardMovedOn() {
        clearWatch.otherChange()
        pendingCaptures.clipboardMovedOn()
    }

    private func captureImage(_ raw: Data, sourceBundleID: String?, appName: String?, changeCount: Int) {
        // PNG はそのまま使えるので、その場で記録する。
        // 「次の 1 回だけ記録しない」の間も、記録するはずだったか（大きさの上限）を確かめてから使い切るため、その場で変換する
        if raw.isPNG || pause == .once {
            guard let (item, png) = Self.imageItem(raw, sourceBundleID: sourceBundleID, appName: appName) else { return }
            if png.count > settings.maxImageBytes { noteSkipped(.tooLarge); return }
            if skipByOncePause() { return }
            add(item, imageData: png, changeCount: changeCount)
            return
        }
        // TIFF しか出さないアプリの大きな画像では、変換に秒単位でかかることがあるので裏で行う
        let job = CaptureJob(id: pendingCaptures.begin(changeCount: changeCount))
        captureJobs.append(job)
        captureQueue.async { [weak self] in
            job.result = autoreleasepool { Self.imageItem(raw, sourceBundleID: sourceBundleID, appName: appName) }
            DispatchQueue.main.async { [weak self] in self?.finishCapture(job) }
        }
    }

    /// 履歴に入れる項目と PNG を作る（裏からも呼ぶ）
    nonisolated private static func imageItem(_ raw: Data, sourceBundleID: String?, appName: String?) -> (item: ClipItem, png: Data)? {
        guard let (png, width, height) = ImageCodec.png(raw) else { return nil }
        return (.image(png: png, width: width, height: height, sourceBundleID: sourceBundleID, sourceAppName: appName), png)
    }

    /// 変換を終えた画像を履歴に入れる。1 つの画像につき 1 回だけ働く
    private func finishCapture(_ job: CaptureJob) {
        captureJobs.removeAll { $0 === job }
        guard let done = pendingCaptures.finish(job.id), let (item, png) = job.result else { return }
        if png.count > settings.maxImageBytes { noteSkipped(.tooLarge); return }
        add(item, imageData: png, changeCount: done.capture.changeCount, late: (done.capture.copiedAt, done.onClipboard))
    }

    /// 変換中の画像があれば、終わるのを待って今の履歴に入れる（履歴を切り替える前と、終了の前）
    func settlePendingCaptures() {
        guard !captureJobs.isEmpty else { return }
        captureQueue.sync {}
        captureJobs.forEach(finishCapture)
    }

    /// 「次の 1 回だけ記録しない」を、記録するはずだったコピーで使い切る。使い切って記録しないなら true
    private func skipByOncePause() -> Bool {
        var nextPause = pause
        guard nextPause.useOnce() else { return false }
        pause = nextPause
        noteSkipped(.paused)
        return true
    }

    /// PDF の 1 ページ目を、画面の倍率に合わせた PNG にする
    private static func renderPDF(_ data: Data) -> Data? {
        guard let rep = NSPDFImageRep(data: data), rep.pageCount > 0 else { return nil }
        rep.currentPage = 0
        let scale: CGFloat = 2
        let size = rep.bounds.size
        // 大判の PDF で、巨大な画像を作って固まらないよう、総画素数でも抑える（4,000 万画素まで）
        guard size.width > 0, size.height > 0, size.width * scale < 16_384, size.height * scale < 16_384,
              size.width * size.height * scale * scale <= 40_000_000,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        rep.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
