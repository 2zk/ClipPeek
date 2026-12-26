import AppKit
import ClipPeekCore
import SwiftUI

// MARK: - ターミナルのコマンド（SPEC 5.10、11.1）

/// /usr/local/bin に置く clippeek コマンドへのリンクの状態と、作る・取り除く操作
final class TerminalCommand: ObservableObject {
    static let shared = TerminalCommand()

    let name: String
    let link: CommandLink
    /// アプリの中にコマンドがあるか（.build の実行ファイルを直接動かしているときはない）
    let isBundled: Bool
    /// 一時的な場所で動いていて、リンクを作っても使えなくなるか
    let isTemporary: Bool

    @Published private(set) var state: CommandLink.State
    @Published private(set) var isWorking = false
    @Published private(set) var error: String?

    private init() {
        // ClipPeek Dev は、普段のリンクに触れないよう別の名前にする（build-app.sh と合わせる）
        name = Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true ? "clippeek-dev" : "clippeek"
        let app = Bundle.main.bundleURL
        let target = app.appendingPathComponent("Contents/Helpers/\(name)").path
        link = CommandLink(name: name, target: target)
        isBundled = FileManager.default.isExecutableFile(atPath: target)
        let readOnly = (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        isTemporary = CommandLink.isTemporary(appPath: app.path, isReadOnlyVolume: readOnly)
        state = link.state
    }

    func refresh() {
        let current = link.state
        if current != state {
            state = current
            error = nil
        }
    }

    func install() {
        refresh()
        let prompt = L("ターミナルで \(name) コマンドを使えるようにするため、ClipPeek が \(link.path) にリンクを作ります。",
                       "ClipPeek wants to create a link at \(link.path) so you can use the \(name) command in Terminal.")
        switch state {
        case .notInstalled: run(link.installScript(), prompt: prompt)
        case .broken(let old): run(link.installScript(replacing: old), prompt: prompt)
        case .ready, .other: break
        }
    }

    func remove() {
        refresh()
        guard state == .ready else { return }
        run(link.removeScript(),
            prompt: L("\(name) コマンドを取り除くため、ClipPeek が \(link.path) のリンクを消します。",
                      "ClipPeek wants to delete the link at \(link.path) to remove the \(name) command."))
    }

    /// 管理者として実行する。パスワードを待つ間も ClipPeek を使えるよう、別のプロセス（osascript）に任せる
    private func run(_ script: String, prompt: String) {
        guard !isWorking else { return }
        let before = state
        let p = Process(), errors = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", CommandLink.administratorAppleScript(script, prompt: prompt)]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errors
        p.terminationHandler = { [weak self] p in
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let status = p.terminationStatus
            DispatchQueue.main.async { self?.finished(status: status, message: message, before: before) }
        }
        do {
            try p.run()
            isWorking = true
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func finished(status: Int32, message: String, before: CommandLink.State) {
        isWorking = false
        state = link.state
        // -128 は、パスワードの画面で「キャンセル」を押したとき
        guard status != 0, !message.contains("(-128)") else { return }
        NSLog("ClipPeek: コマンドのリンクを変えられませんでした \(message)")
        // 待っている間に別のものが置かれたときなどは、いまの状態の説明で足りる
        if state == before { error = L("変更できませんでした。下のコマンドをターミナルで実行しても、同じことができます。", "Couldn’t make the change. You can run the command below in Terminal instead.") }
    }
}

struct TerminalCommandSection: View {
    @ObservedObject var command: TerminalCommand

    var body: some View {
        if command.isBundled {
            Section(L("ターミナル", "Terminal")) {
                LabeledContent {
                    HStack {
                        status
                        button.disabled(command.isWorking)
                    }
                } label: {
                    Text(L("\(command.name) コマンド", "\(command.name) command"))
                    Text(L("ターミナルから、ファイルをコピーします", "Copies files from Terminal"))
                }
                details
                if let error = command.error { Note(error, color: .red) }
                if !hidesManual, let manual = command.link.manualCommand(for: command.state) { ManualCommand(text: manual) }
            }
            .onAppear { command.refresh() }
            // ターミナルで手で実行して戻ってきたとき
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in command.refresh() }
        }
    }

    /// 一時的な場所では、作っても使えなくなるので案内だけにする。取り除くことはできる
    private var hidesManual: Bool {
        command.isTemporary && command.state != .ready
    }

    @ViewBuilder private var status: some View {
        switch command.state {
        case .notInstalled: Text(L("未設定", "Not set up"))
        case .ready: StatusBadge(ok: true, text: L("使えます", "Ready to use"))
        case .broken: StatusBadge(ok: false, text: L("リンク先が見つかりません", "Link is broken"))
        case .other: StatusBadge(ok: false, text: L("別のものがあります", "Name already in use"))
        }
    }

    @ViewBuilder private var button: some View {
        switch command.state {
        case .notInstalled: Button(L("使えるようにする…", "Set Up…")) { command.install() }.disabled(command.isTemporary)
        case .broken: Button(L("リンクを作り直す…", "Recreate Link…")) { command.install() }.disabled(command.isTemporary)
        case .ready: Button(L("取り除く…", "Remove…")) { command.remove() }
        case .other: EmptyView()
        }
    }

    @ViewBuilder private var details: some View {
        switch command.state {
        case .ready:
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: L("\(command.name) 見積書.pdf 図.png", "\(command.name) invoice.pdf chart.png"))
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Note(L("このように打つとコピーされ、チャットなどに ⌘V でファイルとして貼れます。履歴にも、普段のコピーと同じように残ります（ターミナルを除外アプリにしているときや、一時停止中は残りません）。",
                       "Type this to copy the files, then press ⌘V in a chat or another app to paste them. They’re added to history like any other copy, unless Terminal is an excluded app or recording is paused."))
            }
        case .other(let destination):
            Note(L("\(command.link.path) に、この ClipPeek が作ったものではないファイルかリンクがあります。上書きも削除もしません。", "\(command.link.path) already exists and wasn’t created by this copy of ClipPeek. It won’t be overwritten or deleted.")
                + (destination.map { L("リンク先: \($0)", " It links to: \($0)") } ?? ""))
        case .notInstalled, .broken:
            if command.isTemporary {
                Note(L("ClipPeek が一時的な場所で動いているため、設定できません。ClipPeek を終了し、Finder で「アプリケーション」フォルダへ移してから開き直してください。",
                       "ClipPeek is running from a temporary location, so this can’t be set up. Quit ClipPeek, move it to the Applications folder in Finder, then open it again."), color: .orange)
            } else {
                Note(L("\(command.link.path) に、ClipPeek の中のコマンドへのリンクを作ります。管理者のパスワードが必要です。", "Creates a link at \(command.link.path) to the command inside ClipPeek. Requires an administrator password."))
            }
        }
    }
}

/// ボタンでうまくいかないときに、手で実行するコマンド
private struct ManualCommand: View {
    let text: String

    var body: some View {
        DisclosureGroup(L("手で実行するとき", "Do it manually")) {
            HStack(alignment: .top) {
                Text(verbatim: text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Spacer()
                Button(L("コピー", "Copy")) {
                    ClipboardMonitor.shared.writeOwnText(text)
                    HUD.shared.show(L("コマンドをコピーしました", "Command copied"))
                }
            }
        }
    }
}
