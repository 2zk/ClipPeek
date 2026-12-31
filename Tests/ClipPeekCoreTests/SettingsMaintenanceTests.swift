import XCTest
@testable import ClipPeekCore

final class SettingsMaintenanceTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        c.firstWeekday = 2
        return c
    }

    private func date(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: s)!
    }

    func testPeriodicClear() {
        let last = date("2026-12-16T14:00:00Z") // 12/16 23:00 JST
        XCTAssertFalse(PeriodicClear.daily.isDue(last: nil, now: last, calendar: cal))
        XCTAssertFalse(PeriodicClear.daily.isDue(last: last, now: date("2026-12-16T14:30:00Z"), calendar: cal))
        XCTAssertTrue(PeriodicClear.daily.isDue(last: last, now: date("2026-12-16T15:05:00Z"), calendar: cal)) // 12/17 0:05 JST
        XCTAssertFalse(PeriodicClear.off.isDue(last: last, now: date("2027-01-16T15:05:00Z"), calendar: cal))
        // 12/17 は木曜。週は月曜から
        XCTAssertFalse(PeriodicClear.weekly.isDue(last: last, now: date("2026-12-19T15:00:00Z"), calendar: cal)) // 12/20 日
        XCTAssertTrue(PeriodicClear.weekly.isDue(last: last, now: date("2026-12-20T15:00:00Z"), calendar: cal)) // 12/21 月
    }

    func testSettingsTransfer() throws {
        var s = AppSettings()
        s.periodicClear = .weekly
        s.limits.maxTextCount = 321
        s.limits.maxFileCount = nil
        s.lastPanelFrame = "frame-on-old-mac"
        s.didOnboard = true
        s.lastTab = "snippets"
        let data = try SettingsTransfer.export(s)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("frame-on-old-mac"))

        var here = AppSettings()
        here.lastPanelFrame = "frame-here"
        here.didOnboard = true
        here.lastTab = "image"
        let back = try SettingsTransfer.importing(data, keepingStateOf: here)
        XCTAssertEqual(back.periodicClear, .weekly)
        XCTAssertEqual(back.limits.maxTextCount, 321)
        XCTAssertNil(back.limits.maxFileCount)
        XCTAssertEqual(back.lastPanelFrame, "frame-here")
        XCTAssertEqual(back.lastTab, "image")
        // 読み込んだ直後に消さない（起点は読み込んだ時点）
        XCTAssertEqual(back.lastPeriodicClear?.timeIntervalSinceNow ?? -999, 0, accuracy: 5)

        XCTAssertThrowsError(try SettingsTransfer.importing(Data("{}".utf8), keepingStateOf: here)) {
            XCTAssertEqual($0 as? SettingsTransfer.ImportError, .notSettingsFile)
        }
        let newer = text.replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 99")
        XCTAssertThrowsError(try SettingsTransfer.importing(Data(newer.utf8), keepingStateOf: here)) {
            XCTAssertEqual($0 as? SettingsTransfer.ImportError, .newerVersion(99))
        }
    }

    /// 設定を読み込むと記録や送り先がゆるくなるものを、読み込む前に知らせる
    func testSettingsPrivacyChanges() {
        let current = AppSettings()
        XCTAssertEqual(SettingsTransfer.privacyChanges(from: current, to: current), [])
        var loose = current
        loose.excludeSensitivePatterns = false
        loose.skipConcealed = false
        loose.excludedBundleIDs = Array(current.excludedBundleIDs.dropFirst())
        loose.linkPreview = .automatic
        loose.snippetSyncFolder = "/Volumes/共有"
        let changes = SettingsTransfer.privacyChanges(from: current, to: loose)
        XCTAssertTrue(changes.contains(.sensitivePatternsOff))
        XCTAssertTrue(changes.contains(.concealedRecorded))
        XCTAssertTrue(changes.contains(.linkPreviewAutomatic))
        XCTAssertTrue(changes.contains(.snippetSyncFolder("/Volumes/共有")))
        if !current.excludedBundleIDs.isEmpty { XCTAssertTrue(changes.contains(.excludedAppsRemoved(1))) }
        // きびしくなる向きの変化は知らせない
        XCTAssertEqual(SettingsTransfer.privacyChanges(from: loose, to: current).filter {
            if case .snippetSyncFolder = $0 { return false }
            if case .customPatternsChanged = $0 { return false }
            return true
        }, [])
    }

    /// 読み込むと履歴が消えやすくなるものを、読み込む前に知らせる
    func testSettingsHistoryChanges() {
        let current = AppSettings()
        XCTAssertEqual(SettingsTransfer.historyChanges(from: current, to: current), [])
        for change: (inout HistoryLimits) -> Void in [{ $0.maxTextCount = 999 }, { $0.imageMaxAgeDays = 7 }, { $0.maxFileCount = 1 }] {
            var smaller = current
            change(&smaller.limits)
            XCTAssertEqual(SettingsTransfer.historyChanges(from: current, to: smaller), [.limitsReduced])
            // 大きくなる向きは知らせない
            XCTAssertEqual(SettingsTransfer.historyChanges(from: smaller, to: current), [])
        }
        // 無制限からは、どんな上限でも小さくなる
        var unlimited = current
        unlimited.limits = .unlimited
        XCTAssertEqual(SettingsTransfer.historyChanges(from: unlimited, to: current), [.limitsReduced])
        XCTAssertEqual(SettingsTransfer.historyChanges(from: current, to: unlimited), [])
        var clearing = current
        clearing.clearOnQuit = true
        clearing.periodicClear = .daily
        XCTAssertEqual(SettingsTransfer.historyChanges(from: current, to: clearing), [.clearOnQuit, .periodicClear(.daily)])
        XCTAssertEqual(SettingsTransfer.historyChanges(from: clearing, to: clearing), [])
        XCTAssertEqual(SettingsTransfer.historyChanges(from: clearing, to: current), [])
    }
}
