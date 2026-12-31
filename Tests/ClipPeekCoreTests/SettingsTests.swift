import XCTest
@testable import ClipPeekCore

/// 設定の保存と読み込み
final class SettingsRoundTripTests: XCTestCase {
    /// JSON の値をすべて既定から変える（真偽は反転、数は増やす。文字は選択肢のことがあるのでそのまま）
    private func perturb(_ v: Any) -> Any {
        if let d = v as? [String: Any] { return d.mapValues(perturb) }
        if let a = v as? [Any] { return a.map(perturb) }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return !n.boolValue }
            let x = n.doubleValue
            return x == x.rounded() ? NSNumber(value: Int(x) + 1) : NSNumber(value: x + 0.5)
        }
        return v
    }

    /// a と b で違う場所（"screenshot.format" など）
    private func differences(_ a: Any, _ b: Any, path: String = "") -> [String] {
        if let x = a as? [String: Any], let y = b as? [String: Any] {
            return Set(x.keys).union(y.keys).sorted().flatMap { k -> [String] in
                let p = path.isEmpty ? k : "\(path).\(k)"
                guard let xv = x[k], let yv = y[k] else { return [p] }
                return differences(xv, yv, path: p)
            }
        }
        return (a as AnyObject).isEqual(b) ? [] : [path]
    }

    /// 設定を保存して読み戻すと、すべての項目が元に戻る（項目を足したときの、読み込みの書き忘れに気づくため）
    func testEveryEncodedSettingIsDecoded() throws {
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings()))
        var changed = perturb(encoded) as! [String: Any]
        // 選択肢にない値は読むときに既定へ戻すので、別の選択肢にする
        var shot = changed["screenshot"] as! [String: Any]
        shot["delaySeconds"] = ScreenshotSettings.delayChoices.first { $0 != AppSettings().screenshot.delaySeconds }!
        changed["screenshot"] = shot
        // 窓の枠の色は、範囲外の値を既定の色に戻し、不透明にするので、範囲内の別の色にする
        for key in ["windowFrameColor", "quickLookFrameColor", "annotationFrameColor"] {
            changed[key] = ["r": 0.25, "g": 0.5, "b": 0.75, "a": 1.0]
        }
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: changed))
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded))
        XCTAssertEqual(differences(changed, again), [], "保存しても読み戻せない設定の項目")
    }

    func testDecodingFallsBackForMissingAndBadValues() throws {
        // 項目のない古い保存データと、知らない選択肢は、既定の値になる
        let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old, AppSettings())
        let bad = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"language":"klingon"}"#.utf8))
        XCTAssertEqual(bad.language, AppSettings().language)
    }

    func testNewSettingsDecodeWithDefaults() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s.appearance, .system)
        XCTAssertEqual(s.fixedTab, .unchanged)
        XCTAssertEqual(s.fixedAutoHideSeconds, 0)
        XCTAssertEqual(s.folderImageDoubleClick, .defaultApp)
        XCTAssertEqual(s.pathFormat, .full)
        XCTAssertFalse(s.recordPDF)
        XCTAssertTrue(s.recordURL)
        XCTAssertTrue(s.colorSwatches)
        XCTAssertEqual(s.draftUnfinishedLimit, 10)
        XCTAssertEqual(s.draftPastedLimit, 5)
        XCTAssertEqual(s.draftPastedDays, 7)
        // 窓の枠の色は、既定では付けない。付けるときの初めの色は、FloatPeek と同じオレンジ
        XCTAssertFalse(s.windowFrameColored)
        XCTAssertEqual(s.windowFrameColor.hex, "#FF9500")
    }

    func testWindowFrameColorPersistsAndNormalizes() throws {
        var s = AppSettings()
        s.windowFrameColored = true
        s.windowFrameColor = blue
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        // オンにしたことと選んだ色が、読み直しても残る
        XCTAssertEqual(back, s)
        XCTAssertTrue(back.windowFrameColored)
        XCTAssertEqual(back.windowFrameColor, blue)
        // 範囲外の値は既定の色に戻し、透明度は付けない
        XCTAssertEqual(WindowFrameColor.normalized(RGBA(r: 2, g: 0, b: 0)), WindowFrameColor.defaultColor)
        XCTAssertEqual(WindowFrameColor.normalized(RGBA(r: .nan, g: 0, b: 0)), WindowFrameColor.defaultColor)
        XCTAssertEqual(WindowFrameColor.normalized(RGBA(r: 0.2, g: 0.3, b: 0.4, a: 0.5)).a, 1)
        XCTAssertEqual(try decodeSettings(#"{"windowFrameColor":{"r":-1,"g":0,"b":0}}"#).windowFrameColor, WindowFrameColor.defaultColor)
    }

    // MARK: 窓ごとに分かれていた枠の設定（0.11 まで）の引き継ぎ

    private let blue = RGBA(r: 0, g: 0.5, b: 1)
    private let green = RGBA(r: 0, g: 0.75, b: 0.25)

    private func decodeSettings(_ json: String) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    }

    private func migrated(_ quickLook: (Bool, RGBA), _ annotation: (Bool, RGBA)) -> (colored: Bool, color: RGBA) {
        WindowFrameColor.migrated(quickLook: (quickLook.0, quickLook.1), annotation: (annotation.0, annotation.1))
    }

    /// 色を選んで使っていたときだけオンにする。触っていない（既定のオン・オレンジのまま）なら、新しい既定のオフにする
    func testWindowFrameMigrationTurnsOnOnlyWithChosenColor() {
        let orange = WindowFrameColor.defaultColor
        XCTAssertFalse(migrated((true, orange), (true, orange)).colored)
        XCTAssertTrue(migrated((true, blue), (true, orange)).colored)
        XCTAssertTrue(migrated((true, orange), (true, green)).colored)
        // 片方でもオフにしていれば、オフのまま引き継ぐ
        XCTAssertFalse(migrated((false, orange), (true, blue)).colored)
        XCTAssertFalse(migrated((true, blue), (false, orange)).colored)
        XCTAssertFalse(migrated((false, blue), (false, green)).colored)
    }

    /// 色は、枠を出していた窓の、既定から変えたものを使う
    func testWindowFrameMigrationPrefersCustomizedColor() {
        let orange = WindowFrameColor.defaultColor
        XCTAssertEqual(migrated((true, orange), (true, orange)).color, orange)
        XCTAssertEqual(migrated((true, blue), (true, orange)).color, blue)
        XCTAssertEqual(migrated((true, orange), (true, green)).color, green)
        XCTAssertEqual(migrated((true, blue), (true, green)).color, blue)
        XCTAssertEqual(migrated((false, blue), (true, green)).color, green)
        // どちらもオフでも、選んでいた色は残す
        XCTAssertEqual(migrated((false, orange), (false, green)).color, green)
        // 読めない値は、選んだ色とみなさない
        XCTAssertEqual(migrated((true, RGBA(r: 2, g: 0, b: 0)), (true, green)).color, green)
    }

    /// 古い版が保存した設定（共通の設定がないもの）と、古い版で書き出したファイルから引き継ぐ
    func testWindowFrameMigratesFromOldData() throws {
        let old = #"{"quickLookFrameColored":true,"annotationFrameColored":true,"annotationFrameColor":{"r":0,"g":0.5,"b":1,"a":1}}"#
        let s = try decodeSettings(old)
        XCTAssertTrue(s.windowFrameColored)
        XCTAssertEqual(s.windowFrameColor, blue)

        var file = try XCTUnwrap(JSONSerialization.jsonObject(with: SettingsTransfer.export(AppSettings())) as? [String: Any])
        var settings = try XCTUnwrap(file["settings"] as? [String: Any])
        for key in ["windowFrameColored", "windowFrameColor"] { XCTAssertNotNil(settings.removeValue(forKey: key)) }
        for key in ["quickLookFrameColored", "annotationFrameColored"] { settings[key] = true }
        settings["quickLookFrameColor"] = ["r": 0, "g": 0.5, "b": 1, "a": 1]
        file["settings"] = settings
        let imported = try SettingsTransfer.importing(JSONSerialization.data(withJSONObject: file), keepingStateOf: AppSettings())
        XCTAssertTrue(imported.windowFrameColored)
        XCTAssertEqual(imported.windowFrameColor, blue)
    }

    /// 共通の設定があれば、古い設定が食い違っていても使わない
    func testWindowFrameSettingWinsOverOldOnes() throws {
        let s = try decodeSettings(#"{"windowFrameColored":true,"windowFrameColor":{"r":0,"g":0.5,"b":1,"a":1},"quickLookFrameColored":false,"annotationFrameColor":{"r":0,"g":0.75,"b":0.25,"a":1}}"#)
        XCTAssertTrue(s.windowFrameColored)
        XCTAssertEqual(s.windowFrameColor, blue)
        XCTAssertTrue(s.quickLookFrameColored)
        XCTAssertEqual(s.annotationFrameColor, blue)
    }

    /// 古い版に戻しても選んだものが残るよう、古い設定にも同じ値を書く
    func testWindowFrameWritesOldKeysForOlderVersions() throws {
        var s = AppSettings()
        s.windowFrameColored = true
        s.windowFrameColor = green
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        for key in ["quickLookFrameColored", "annotationFrameColored"] { XCTAssertEqual(json[key] as? Bool, true, key) }
        for key in ["quickLookFrameColor", "annotationFrameColor"] { XCTAssertEqual((json[key] as? [String: Any])?["g"] as? Double, 0.75, key) }
        // 古い版が保存すると共通の設定は消える。もう一度上げても、同じものに戻る
        for key in ["windowFrameColored", "windowFrameColor"] { json.removeValue(forKey: key) }
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json)), s)
    }

    func testWindowFrameLook() {
        let look = WindowFrameColor.look(colored: true, color: blue, fullScreen: false, osMajorVersion: 26)
        XCTAssertEqual(look, WindowFrameLook(color: blue, width: 4, innerCornerRadius: 12))
        XCTAssertEqual(WindowFrameColor.look(colored: true, color: blue, fullScreen: false, osMajorVersion: 15)?.innerCornerRadius, 6)
        // オフのときと、窓の縁がないフルスクリーンでは出さない
        XCTAssertNil(WindowFrameColor.look(colored: false, color: blue, fullScreen: false, osMajorVersion: 26))
        XCTAssertNil(WindowFrameColor.look(colored: true, color: blue, fullScreen: true, osMajorVersion: 26))
    }

    func testTemporaryModeSettingDecodes() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(s.temporaryModeHidesSnippetsAndFolders)
    }
}

final class GlobalShortcutTests: XCTestCase {
    func testDefaultsAndOverrides() throws {
        var s = GlobalShortcuts()
        XCTAssertEqual(s.shortcut(for: .panel)?.display, "⌃⌘V")
        XCTAssertNil(s.shortcut(for: .screenshotWindow))
        let w = KeyShortcut(keyCode: 13, modifiers: KeyShortcut.control | KeyShortcut.cmd, keyLabel: "W")
        s.set(w, for: .screenshotWindow)
        XCTAssertEqual(s.shortcut(for: .screenshotWindow), w)
        XCTAssertEqual(s.action(using: w), .screenshotWindow)
        XCTAssertNil(s.action(using: w, except: .screenshotWindow))
        // 外す
        s.set(nil, for: .panel)
        XCTAssertNil(s.shortcut(for: .panel))
        XCTAssertTrue(s.removed.contains("panel"))
        // 既定と同じものを入れ直すと、記録を残さない
        s.set(GlobalAction.panel.defaultShortcut, for: .panel)
        XCTAssertEqual(s.shortcut(for: .panel)?.display, "⌃⌘V")
        XCTAssertTrue(s.assigned["panel"] == nil && !s.removed.contains("panel"))
        // 既定で割り当てるのはパネルだけ。ほかは、割り当てて外すと記録を残さない
        XCTAssertEqual(GlobalAction.allCases.filter { $0.defaultShortcut != nil }, [.panel])
        s.set(w, for: .settings)
        s.set(nil, for: .settings)
        XCTAssertNil(s.shortcut(for: .settings))
        XCTAssertTrue(s.assigned["settings"] == nil && !s.removed.contains("settings"))
        let back = try JSONDecoder().decode(GlobalShortcuts.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        let empty = try JSONDecoder().decode(GlobalShortcuts.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, GlobalShortcuts())
    }

    func testUsableGlobally() {
        let cmdShift4 = KeyShortcut(keyCode: 21, modifiers: KeyShortcut.cmd | KeyShortcut.shift, keyLabel: "4")
        XCTAssertTrue(cmdShift4.isUsableGlobally)
        XCTAssertFalse(cmdShift4.isUsable)
        XCTAssertFalse(KeyShortcut(keyCode: 9, modifiers: KeyShortcut.cmd, keyLabel: "V").isUsableGlobally)
    }

    func testSystemShortcutParsing() {
        // ⇧⌘4（30）を無効にし、⇧⌘5（184）を ⌃⌥5 に変えた設定
        let plist: [String: Any] = [
            "30": ["enabled": false, "value": ["parameters": [52, 21, 0x120000], "type": "standard"]] as [String: Any],
            "184": ["enabled": true, "value": ["parameters": [53, 23, 0xC0000], "type": "standard"]] as [String: Any],
        ]
        let entries = SystemShortcuts.entries(symbolicHotKeys: plist)
        let cmdShift4 = KeyShortcut(keyCode: 21, modifiers: KeyShortcut.cmd | KeyShortcut.shift, keyLabel: "4")
        XCTAssertNil(SystemShortcuts.conflict(cmdShift4, in: entries))
        // 設定ファイルに載っていない ⇧⌘3 は既定で有効とみなす
        let cmdShift3 = KeyShortcut(keyCode: 20, modifiers: KeyShortcut.cmd | KeyShortcut.shift, keyLabel: "3")
        XCTAssertEqual(SystemShortcuts.conflict(cmdShift3, in: entries)?.id, 28)
        let ctrlOpt5 = KeyShortcut(keyCode: 23, modifiers: KeyShortcut.control | KeyShortcut.option, keyLabel: "5")
        XCTAssertEqual(SystemShortcuts.conflict(ctrlOpt5, in: entries)?.id, 184)
        XCTAssertNil(SystemShortcuts.conflict(GlobalAction.panel.defaultShortcut!, in: entries))
    }
}

final class DockIconTests: XCTestCase {
    /// 既定は表示。この項目がない前の版の設定も表示になり、非表示は保存と書き出しで残る
    func testDockIconDefaultsToShown() throws {
        XCTAssertTrue(AppSettings().showDockIcon)
        XCTAssertTrue(try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showMenuBarIcon": false}"#.utf8)).showDockIcon)
        var s = AppSettings()
        s.showDockIcon = false
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).showDockIcon)
        XCTAssertFalse(try SettingsTransfer.importing(SettingsTransfer.export(s), keepingStateOf: AppSettings()).showDockIcon)
    }
}

final class ClampTests: XCTestCase {
    func testClampedFixesOutOfRangeNumbers() {
        var s = AppSettings()
        s.listExcerptLength = -1
        s.maxTextLength = 0
        s.draftUnfinishedLimit = 0
        s.draftPastedLimit = -3
        s.draftPastedDays = -1
        let c = s.clamped()
        XCTAssertEqual(c.listExcerptLength, 10)
        XCTAssertEqual(c.maxTextLength, 1_000)
        XCTAssertEqual(c.draftUnfinishedLimit, 1)
        XCTAssertEqual(c.draftPastedLimit, 0)
        XCTAssertEqual(c.draftPastedDays, 1)
        // 負の上限を渡されても落ちない
        XCTAssertEqual(TextClassifier.excerpt("abcdef", limit: -1), "a…")
        var book = DraftBook()
        book.recordPasted("x", limit: -1)
        XCTAssertTrue(book.pasted.isEmpty)
    }

    func testImportedSettingsAreClamped() throws {
        var s = AppSettings()
        s.limits.maxTextCount = 0
        s.limits.textMaxAgeDays = -3
        s.limits.maxFileCount = -1
        s.limits.maxImageCount = 5_000_000
        s.restoreDelay = -1
        s.maxTextLength = 5
        let data = try SettingsTransfer.export(s)
        let back = try SettingsTransfer.importing(data, keepingStateOf: AppSettings())
        XCTAssertNil(back.limits.maxTextCount) // 0 は「無制限」（すべて消すことにはしない）
        XCTAssertNil(back.limits.textMaxAgeDays)
        XCTAssertNil(back.limits.maxFileCount)
        XCTAssertEqual(back.limits.maxImageCount, 1_000_000)
        XCTAssertEqual(back.limits.fileMaxAgeDays, 30)
        XCTAssertEqual(back.restoreDelay, 0.2)
        XCTAssertEqual(back.maxTextLength, 1_000)
    }
}
