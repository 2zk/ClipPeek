import Foundation

// MARK: - ターミナルのコマンド clippeek（SPEC 5.10）

/// 引数の解釈、パスの解決、表示する文。クリップボードへの書き込みは ClipPeekCLI が行う
public enum CopyCommand {
    /// 終了コード
    public static let success: Int32 = 0, failure: Int32 = 1, usageError: Int32 = 2

    public enum Request: Equatable {
        case help, version
        case copy([String])
        /// 使い方の誤り。理由がないのは、ファイルを 1 つも指定していないとき
        case invalid(Bilingual?)
    }

    /// 引数（コマンドの名前は除く）を読む。`--` より後は、「-」で始まるものもファイル名として扱う
    public static func parse(_ arguments: [String]) -> Request {
        let split = arguments.firstIndex(of: "--") ?? arguments.endIndex
        let before = arguments[..<split]
        let options = before.filter { $0.hasPrefix("-") && $0 != "-" }
        if options.contains("--help") { return .help }
        if options.contains("--version") { return .version }
        if let unknown = options.first {
            let name = printable(unknown)
            return .invalid(Bilingual("使えないオプションです: \(name)（「-」で始まるファイル名は、-- の後に書きます）",
                                      "Unknown option: \(name) (put file names that start with “-” after --)"))
        }
        let files = Array(before) + arguments[split...].dropFirst()
        return files.isEmpty ? .invalid(nil) : .copy(files)
    }

    /// 指定されたファイルの絶対パス。見つからないものは、指定されたままの形で missing に入れる
    public static func resolve(_ paths: [String], currentDirectory: String) -> (files: [String], missing: [String]) {
        var files: [String] = [], missing: [String] = []
        for path in paths {
            if let file = absolutePath(path, currentDirectory: currentDirectory) {
                if !files.contains(file) { files.append(file) }
            } else {
                missing.append(path)
            }
        }
        return (files, missing)
    }

    private static func absolutePath(_ path: String, currentDirectory: String) -> String? {
        // 今のフォルダが消されていると、currentDirectory は空になる。「/」の直下の同じ名前のものと取り違えない
        guard path.hasPrefix("/") || currentDirectory.hasPrefix("/") else { return nil }
        let full = path.hasPrefix("/") ? path : currentDirectory + "/" + path
        // 空の名前は今のフォルダにしない。「ファイル/」のような誤りも、ここで見つからないことになる
        guard !path.isEmpty, access(full, F_OK) == 0 else { return nil }
        let parts = full.split(separator: "/").filter { $0 != "." }
        guard parts.contains("..") else { return "/" + parts.joined(separator: "/") }
        // 「..」は、途中にリンクがあると、文字の上で 1 つ戻るだけでは違う場所になる。
        // 最後の名前がリンクのときは、Finder のコピーと同じく、リンクそのものを指す
        guard let last = parts.last, last != ".." else { return CommandLink.realPath(full) }
        let parent = "/" + parts.dropLast().joined(separator: "/")
        return CommandLink.realPath(parent).map { ($0 == "/" ? "" : $0) + "/" + last }
    }

    /// 端末に出す名前。制御文字（端末の表示を変えられる）は「?」にする
    static func printable(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.map { $0.properties.generalCategory == .control ? "?" : $0 }))
    }

    public static func copied(_ count: Int) -> Bilingual {
        Bilingual("\(count) 件をコピーしました", count == 1 ? "Copied 1 item" : "Copied \(count) items")
    }

    public static func notFound(_ missing: [String]) -> Bilingual {
        let list = missing.map { "\n  " + ($0.isEmpty ? "\"\"" : printable($0)) }.joined()
        return Bilingual("見つからないため、何もコピーしませんでした:\(list)", "Nothing was copied because these weren’t found:\(list)")
    }

    public static let writeFailed = Bilingual("クリップボードに書き込めませんでした", "Couldn’t write to the clipboard")

    public static func usage(_ name: String) -> Bilingual {
        Bilingual("""
        使い方: \(name) ファイル...

        Finder の ⌘C と同じように、ファイルやフォルダをクリップボードに入れます。
        このあとチャットなどで ⌘V を押すと、ファイルとして貼れます。

          --help     この説明を出す
          --version  バージョンを出す
          --         これより後を、すべてファイル名として扱う
        """, """
        Usage: \(name) file...

        Copies files and folders to the clipboard, just like ⌘C in Finder.
        Press ⌘V in a chat or another app to paste them as files.

          --help     Show this help
          --version  Show the version
          --         Treat everything after this as file names
        """)
    }

    /// コマンドの実体（〜.app/Contents/Helpers/clippeek）が入っているアプリのバージョン
    public static func version(executable: String) -> String? {
        guard let real = CommandLink.realPath(executable) else { return nil }
        let contents = URL(fileURLWithPath: real).deletingLastPathComponent().deletingLastPathComponent()
        return NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))?["CFBundleShortVersionString"] as? String
    }
}

// MARK: - コマンドへのリンク（SPEC 11.1）

/// /usr/local/bin に置く、アプリの中のコマンドへのリンク。状態の判定と、リンクを作る・取り除く命令の組み立て
public struct CommandLink: Equatable, Sendable {
    /// リンクを置く場所
    public let path: String
    /// アプリの中のコマンド
    public let target: String

    public init(name: String, target: String, directory: String = "/usr/local/bin") {
        path = directory + "/" + name
        self.target = target
    }

    public enum State: Equatable, Sendable {
        case notInstalled
        /// このアプリのコマンドを指している
        case ready
        /// ClipPeek のコマンドを指しているが、行き先がない（アプリを移した・消したとき）。destination はリンクに書かれているままの行き先
        case broken(destination: String)
        /// 同じ名前の別のもの。リンクなら destination に行き先が入る
        case other(destination: String?)
    }

    public var state: State {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            // 「ない」とわかったときだけ、作れることにする
            return errno == ENOENT ? .notInstalled : .other(destination: nil)
        }
        guard info.st_mode & S_IFMT == S_IFLNK,
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return .other(destination: nil) }
        if let real = Self.realPath(path) {
            return real == Self.realPath(target) ? .ready : .other(destination: destination)
        }
        let ours = destination.hasSuffix(".app/Contents/Helpers/" + (path as NSString).lastPathComponent)
        return ours ? .broken(destination: destination) : .other(destination: destination)
    }

    static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// アプリが一時的な場所で動いているか。ここへのリンクは、すぐに使えなくなる。
    /// ダウンロードしたまま開くと、macOS が一時的な場所で動かすことがある（App Translocation）。DMG の中から開いたときも含む
    public static func isTemporary(appPath: String, isReadOnlyVolume: Bool) -> Bool {
        appPath.contains("/AppTranslocation/") || (appPath.hasPrefix("/Volumes/") && isReadOnlyVolume)
    }

    // MARK: 命令

    /// 管理者として実行する、リンクを作る命令。確かめてからパスワードを入れるまでに変わることもあるので、
    /// 命令の中でも確かめ、別のものがあれば何もしない。行き先のないリンクを作り直すときは、その行き先を replacing に渡す
    public func installScript(replacing old: String? = nil) -> String {
        let p = Self.shellQuoted(path)
        let clear = old.map { "[ -L \(p) ] && [ \"$(/usr/bin/readlink \(p))\" = \(Self.shellQuoted($0)) ] && /bin/rm \(p) && " } ?? ""
        return "umask 022; /bin/mkdir -p \(Self.shellQuoted(directory)) && \(clear)[ ! -e \(p) ] && [ ! -L \(p) ] && /bin/ln -s \(Self.shellQuoted(target)) \(p)"
    }

    /// 管理者として実行する、リンクを取り除く命令。このアプリのコマンドを指すリンクだけを消す。
    /// 行き先の文字で比べると、濁点の表し方（NFC と NFD）の違いで合わないことがあるので、同じ実体かで比べる
    public func removeScript() -> String {
        let p = Self.shellQuoted(path)
        return "[ -L \(p) ] && [ \(p) -ef \(Self.shellQuoted(target)) ] && /bin/rm \(p)"
    }

    /// 利用者がターミナルで実行する命令。手を出さない状態（別のものがあるとき）では nil
    public func manualCommand(for state: State) -> String? {
        let p = Self.shellQuoted(path), link = "sudo ln -s \(Self.shellQuoted(target)) \(p)"
        switch state {
        case .notInstalled: return "sudo mkdir -p \(Self.shellQuoted(directory)) && \(link)"
        case .broken: return "sudo rm \(p) && \(link)"
        case .ready: return "sudo rm \(p)"
        case .other: return nil
        }
    }

    private var directory: String { (path as NSString).deletingLastPathComponent }

    /// 命令を、macOS の画面でパスワードを求めてから管理者として実行する AppleScript
    public static func administratorAppleScript(_ script: String, prompt: String) -> String {
        "do shell script \(appleScriptQuoted(script)) with prompt \(appleScriptQuoted(prompt)) with administrator privileges"
    }

    /// シェルで 1 つの言葉として読まれる形。引用符が要らないものはそのまま
    static func shellQuoted(_ s: String) -> String {
        let plain = !s.isEmpty && s.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || "/._-".utf8.contains($0)
        }
        return plain ? s : "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    static func appleScriptQuoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: #"\"#, with: #"\\"#).replacingOccurrences(of: "\"", with: #"\""#) + "\""
    }
}
