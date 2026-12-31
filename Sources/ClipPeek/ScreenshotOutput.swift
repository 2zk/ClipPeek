import AppKit
import ClipPeekCore
import UniformTypeIdentifiers

// MARK: - 撮った後（SPEC 8.2、8.3）

enum ScreenshotOutput {
    private static let shutterPath = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"

    /// 縮小と画像の書き出しを行う裏のキュー（撮った順に終わるよう、1 本にする）
    private static let encodeQueue = DispatchQueue(label: "ClipPeek.screenshotEncode", qos: .userInitiated)

    /// クリップボードに入れる・保存する・履歴に残すを、設定に従って行う
    static func deliver(_ captured: CGImage, scale: CGFloat, screen: NSScreen, appName: String?) {
        let s = AppModel.shared.settings.screenshot
        // 音と光は撮った瞬間に出す（書き出しを待つと遅れて聞こえる）
        if s.shutterSound { NSSound(contentsOfFile: shutterPath, byReference: true)?.play() }
        if s.flashScreen { flash(screen) }
        // 縮小と PNG・JPEG への書き出しは裏で行う（5K の画面全体では数百 ms かかり、その間パネルやメニューが止まるため）
        let saveJPEG = s.saveToFolder && s.format == .jpeg
        nonisolated(unsafe) let screen = screen // 裏では触らず、メインに戻ってから使う
        encodeQueue.async {
            let small = s.resolution == .points && scale > 1 ? ImageCodec.resample(captured, factor: 1 / scale) : nil
            let image = small ?? captured
            let dpiScale = small == nil ? scale : 1
            // 画像には 144dpi（Retina）の情報を付け、対応するアプリでは見た目の大きさで出るようにする
            let png = ImageCodec.encode(image, type: .png, dpi: 72 * dpiScale)
            let jpeg = png != nil && saveJPEG ? ImageCodec.encode(image, type: .jpeg, dpi: 72 * dpiScale) : nil
            DispatchQueue.main.async {
                guard let png else {
                    HUD.shared.show(L("画像を作れませんでした", "Couldn't create the image"))
                    return
                }
                finish(image, png: png, jpeg: jpeg, dpiScale: dpiScale, screen: screen, appName: appName, settings: s)
            }
        }
    }

    /// 書き出した後（メインスレッド）: ファイルに保存し、注釈エディタを開くか、クリップボードと履歴に入れてサムネイルを出す
    private static func finish(_ image: CGImage, png: Data, jpeg: Data?, dpiScale: CGFloat, screen: NSScreen, appName: String?, settings s: ScreenshotSettings) {
        // ファイルには、撮影後の動きにかかわらず、撮ったままをすぐに保存する（SPEC 8.2）
        var fileURL: URL?, saveError: String?
        if s.saveToFolder {
            do {
                fileURL = try save(image, png: png, jpeg: jpeg, dpiScale: dpiScale, settings: s, appName: appName)
            } catch {
                saveError = error.localizedDescription
            }
        }
        // 撮影後の動き「注釈エディタを開く」: クリップボードと履歴には、エディタで書き出したときに編集後の画像を入れる
        if s.afterCapture == .editor {
            if let saveError {
                HUD.shared.show(L("保存できませんでした（\(saveError)）。注釈エディタの ⌘S でもう一度保存できます", "Couldn't save (\(saveError)). Press ⌘S in the annotation editor to try again."), duration: 5)
            }
            AnnotationEditorController.shared.openFreshCapture(png: png, fileURL: fileURL)
            return
        }
        // 保存に失敗したときは、画像を失わないよう、入れない設定でもクリップボードに入れる（SPEC 8.2）
        let stored = store(image, png: png, fileURL: fileURL, alwaysCopy: saveError != nil)

        if let saveError {
            HUD.shared.show(L("保存できませんでした（\(saveError)）。画像はクリップボードに入れました。", "Couldn't save (\(saveError)). The image was copied to the clipboard."), duration: 5)
        }
        if s.afterCapture == .thumbnail {
            let size = NSSize(width: CGFloat(image.width) / dpiScale, height: CGFloat(image.height) / dpiScale)
            let shown = NSImage(cgImage: image, size: size)
            ThumbnailStack.shared.add(Thumbnail(image: shown, png: png, fileURL: fileURL, historyID: stored.newItemID, editID: stored.itemID), on: screen)
        }
    }

    /// 撮影直後に開いた注釈エディタで、初めて書き出したとき: 書き出した画像を、設定に従ってクリップボードと履歴に入れる（SPEC 8.2）。
    /// fileURL は撮ったままを保存したファイル。ここではファイルを作らず、書き換えもしない
    static func deliverEdited(_ image: CGImage, png: Data, fileURL: URL?) -> UUID? {
        store(image, png: png, fileURL: fileURL).itemID
    }

    private struct Stored {
        /// この撮影で新しく入った履歴の項目。サムネイルの「削除」で消してよいのは、この項目だけ
        var newItemID: UUID?
        /// 注釈エディタで直す項目（同じ画像がすでに履歴にあったときは、その項目）
        var itemID: UUID?
    }

    /// クリップボードに入れる・履歴に残すを、設定に従って行う。fileURL は、撮ったままを保存したファイル。
    /// alwaysCopy なら、設定にかかわらずクリップボードに入れる
    private static func store(_ image: CGImage, png: Data, fileURL: URL?, alwaysCopy: Bool = false) -> Stored {
        let s = AppModel.shared.settings.screenshot
        let model = AppModel.shared
        var stored = Stored()
        var changeCount: Int?
        if s.copyToClipboard || alwaysCopy {
            changeCount = ClipboardMonitor.shared.writeOwnImage(png)
        }
        guard s.addToHistory else { return stored }
        guard png.count <= model.settings.maxImageBytes else {
            model.noteSkipped(.tooLarge)
            return stored
        }
        // 同じ画像がすでに履歴（ピン留めを含む）にあったときは、それをサムネイルの「削除」で消さない
        let hash = ClipItem.imageHash(png)
        let existed = model.history.items.contains { $0.contentHash == hash }
        var item = ClipItem.image(png: png, width: image.width, height: image.height,
                                  sourceBundleID: Bundle.main.bundleIdentifier, sourceAppName: ClipItem.screenshotSourceName)
        // 注釈を付けた画像を隣に保存できるよう、撮ったファイルを覚えておく（SPEC 9.2）
        item.screenshotPath = fileURL?.path
        guard let id = model.add(item, imageData: png, changeCount: changeCount) else { return stored }
        if !existed { stored.newItemID = id }
        stored.itemID = id
        // 同じ画像がすでにあったときも、今回保存したファイルを、撮ったファイルとして覚える
        if existed, let url = fileURL, var existing = model.history.item(id: id), existing.kind == .image {
            existing.screenshotPath = url.path
            model.history.update(existing)
            model.historyDidChange()
        }
        return stored
    }

    /// ファイルのない画像を直して保存するとき: スクリーンショットの保存先に、名前の書式で保存する
    static func saveEdited(_ image: CGImage, png: Data, scale: CGFloat) throws -> URL {
        var s = AppModel.shared.settings.screenshot
        s.format = .png
        return try save(image, png: png, dpiScale: scale, settings: s, appName: "edited")
    }

    /// ファイルのある画像を直して保存するとき: 元のファイルを変えず、隣に「元の名前-edited.png」として保存する。
    /// 同じ名前があるときは番号を付け、ほかのファイルを上書きしない（SPEC 9.2）
    static func saveEdited(png: Data, beside original: URL) throws -> URL {
        let base = (AnnotationOrigin.editedFileName(for: original) as NSString).deletingPathExtension
        return try writeNew(png, base: base, ext: "png", in: original.deletingLastPathComponent())
    }

    /// jpeg: 裏で書き出しておいた JPEG（なければここで書き出す）
    private static func save(_ image: CGImage, png: Data, jpeg: Data? = nil, dpiScale: CGFloat, settings s: ScreenshotSettings, appName: String?) throws -> URL {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: s.folderPath, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let seq = UserDefaults.standard.integer(forKey: DefaultsKey.screenshotSequence) + 1
        UserDefaults.standard.set(seq, forKey: DefaultsKey.screenshotSequence)
        let base = ScreenshotNaming.baseName(format: s.fileNameFormat, date: Date(), sequence: seq, appName: appName)
        let ext = s.format.fileExtension
        let data: Data
        if s.format == .png {
            data = png
        } else {
            guard let jpeg = jpeg ?? ImageCodec.encode(image, type: .jpeg, dpi: 72 * dpiScale) else { throw CocoaError(.fileWriteUnknown) }
            data = jpeg
        }
        return try writeNew(data, base: base, ext: ext, in: dir)
    }

    /// 新しいファイルに書く。同じ名前のファイルがあるときは番号を付ける。書く直前に別のファイルができたときも上書きしない
    private static func writeNew(_ data: Data, base: String, ext: String, in dir: URL) throws -> URL {
        let fm = FileManager.default
        for _ in 0..<5 {
            let name = ScreenshotNaming.uniqueFileName(base: base, ext: ext) { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
            let url = dir.appendingPathComponent(name)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// 見た目の大きさに縮めてコピーする（SPEC 8.3）。クリップボードに残すコピーなので、履歴にも記録する（SPEC 5.7）
    static func copyAtDisplaySize(_ data: Data, scale: CGFloat) {
        guard scale > 1, let image = ImageCodec.decode(data),
              let small = ImageCodec.resample(image, factor: 1 / scale), let png = ImageCodec.encode(small, type: .png, dpi: 72) else {
            HUD.shared.show(L("見た目の大きさにできませんでした", "Couldn't shrink to on-screen size"))
            return
        }
        let change = ClipboardMonitor.shared.writeOwnImage(png)
        let id = AppModel.shared.recordOwnImage(.image(png: png, width: small.width, height: small.height,
                                                       sourceBundleID: Bundle.main.bundleIdentifier, sourceAppName: ClipItem.ownSourceName),
                                                data: png, changeCount: change)
        // 後で元の画像を塗りつぶしたときに、縮めたほうも作り直せるように
        AppModel.shared.noteShrunkCopy(itemID: id, source: ClipItem.imageHash(data), hash: ClipItem.imageHash(png))
        HUD.shared.show(L("見た目の大きさ（\(small.width)×\(small.height)）でコピーしました", "Copied at on-screen size (\(small.width)×\(small.height))"))
    }

    /// 撮影したときに画面を白く光らせる（SPEC 11.4、既定はオフ）
    private static func flash(_ screen: NSScreen) {
        let w = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.setFrame(screen.frame, display: false)
        w.level = .screenSaver
        w.backgroundColor = .white
        w.isOpaque = false
        w.alphaValue = 0.6
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.orderFrontRegardless()
        // 「視差効果を減らす」のときは、薄れていく動きをやめて、一瞬だけ出して消す（SPEC 13.2）
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { w.orderOut(nil) }
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            w.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { w.orderOut(nil) } })
    }
}
