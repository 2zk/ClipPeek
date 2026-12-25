import AppKit
import ClipPeekCore

// MARK: - 表示言語（SPEC 11.1、13.1）

/// 表示言語。起動したときに決め、途中では変えない（作り終えたメニューや窓と食い違わないように）。
/// 設定で変えたときは、開き直すと反映される
nonisolated enum Lang {
    /// 裏のスレッドで最初に使われることもあるので、AppModel ではなく保存した設定から決める
    static let isEnglish: Bool = {
        let saved = UserDefaults.standard.data(forKey: DefaultsKey.settings).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }
        return resolve((saved ?? AppSettings()).language)
    }()

    static func resolve(_ setting: AppSettings.Language) -> Bool {
        switch setting {
        case .ja: return false
        case .en: return true
        case .system: return !(Locale.preferredLanguages.first ?? "ja").hasPrefix("ja")
        }
    }

    /// 選んだ言語が、いま表示している言語と違うか（開き直しが要るか）
    static func needsRelaunch(for setting: AppSettings.Language) -> Bool { resolve(setting) != isEnglish }

    /// 日付・相対時刻の書き方
    static var locale: Locale { Locale(identifier: isEnglish ? "en_US" : "ja_JP") }
}

/// 日本語と英語を並べて書き、表示言語に合うほうを返す。式展開（\(n) など）もそのまま書ける
@inline(__always)
nonisolated func L(_ ja: String, _ en: String) -> String { Lang.isEnglish ? en : ja }

/// Core の列挙型などが持つ日本語の表示名を、表示言語に合わせる。英語が用意されていなければ日本語のまま
nonisolated func T(_ ja: String) -> String {
    guard Lang.isEnglish else { return ja }
    return EnglishLabels.table[ja] ?? ja
}

extension Date {
    /// 日付と時刻を、表示言語の書き方で表す（macOS の言語と違う言語を選んでいるときのため）
    nonisolated func localized(date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle) -> String {
        formatted(Date.FormatStyle(date: date, time: time, locale: Lang.locale))
    }
}

extension Bilingual {
    /// 表示言語に合うほう
    nonisolated var text: String { L(ja, en) }
}

extension ClipItem {
    /// 表示する出所名。ClipPeek が付けた名前は、表示の言語に合わせる
    var displaySourceName: String? { sourceAppName.map(T) }
}

extension AppSettings.Language {
    var label: String {
        switch self {
        case .system: return L("システムに従う", "Follow system")
        case .ja: return "日本語"
        case .en: return "English"
        }
    }
}

extension GlobalAction {
    var localizedTitle: String { T(title) }
}

extension AnnotationTool {
    var localizedTitle: String { T(title) }
}

/// ClipPeek を開き直す（表示言語を変えたとき）
enum AppRelauncher {
    static func relaunch() {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app" else {
            HUD.shared.show(L("開発用の起動のため、開き直せません。手で起動し直してください", "Can't relaunch a development build. Please restart it manually."))
            return
        }
        AppModel.shared.flush()
        // 2 つが同時に動いて履歴を取り合わないよう、終わってから開く（1 秒待ってから open する小さな処理を残す）
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // 終わるまで（プロセスが消えるまで）待ってから開く。終了に時間がかかっても、起動し直せるように
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"$0\"",
                       url.path, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try p.run()
            NSApp.terminate(nil)
        } catch {
            HUD.shared.show(L("開き直せませんでした。手で起動し直してください", "Couldn't relaunch. Please restart ClipPeek manually."))
        }
    }
}
