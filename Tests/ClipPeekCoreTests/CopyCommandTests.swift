import XCTest
@testable import ClipPeekCore

/// ターミナルのコマンド clippeek（SPEC 5.10、11.1）
final class CopyCommandTests: XCTestCase {
    private var dir = ""
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let url = fm.temporaryDirectory.appendingPathComponent("CopyCommandTests-\(UUID().uuidString)")
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        dir = try XCTUnwrap(CommandLink.realPath(url.path))
    }

    override func tearDownWithError() throws { try fm.removeItem(atPath: dir) }

    @discardableResult
    private func file(_ name: String) throws -> String {
        let path = dir + "/" + name
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    private func sh(_ script: String) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    // MARK: 引数

    func testParse() {
        XCTAssertEqual(CopyCommand.parse(["a b.pdf", "図.png"]), .copy(["a b.pdf", "図.png"]))
        XCTAssertEqual(CopyCommand.parse(["a", "--help"]), .help)
        XCTAssertEqual(CopyCommand.parse(["--version"]), .version)
        XCTAssertEqual(CopyCommand.parse(["a", "--", "--help", "-x", "--"]), .copy(["a", "--help", "-x", "--"]))
        XCTAssertEqual(CopyCommand.parse(["-"]), .copy(["-"]))
        XCTAssertEqual(CopyCommand.parse([]), .invalid(nil))
        XCTAssertEqual(CopyCommand.parse(["--"]), .invalid(nil))
        guard case .invalid(let reason?) = CopyCommand.parse(["a", "-x\u{1B}[2J"]) else { return XCTFail("知らないオプションを受け付けた") }
        XCTAssertTrue(reason.en.contains("-x?[2J"), "制御文字をそのまま端末に出さない")
    }

    // MARK: パス

    func testResolve() throws {
        let a = try file("見積書 v3.pdf"), b = try file("sub/図.png")
        let r = CopyCommand.resolve(["見積書 v3.pdf", "./sub/図.png", "sub/", ".", b], currentDirectory: dir)
        XCTAssertEqual(r.files, [a, b, dir + "/sub", dir], "同じものは 1 つにまとめ、指定した順に並べる")
        XCTAssertEqual(r.missing, [])
        XCTAssertEqual(CopyCommand.resolve(["../図.png", ".."], currentDirectory: dir + "/sub").missing, ["../図.png"])
        XCTAssertEqual(CopyCommand.resolve([".."], currentDirectory: dir + "/sub").files, [dir])
    }

    func testMissing() throws {
        try file("a.txt")
        XCTAssertEqual(CopyCommand.resolve(["a.txt", "ない.txt", "", "a.txt/"], currentDirectory: dir).missing, ["ない.txt", "", "a.txt/"])
        XCTAssertTrue(CopyCommand.notFound(["ない.txt", ""]).ja.hasSuffix("\n  ない.txt\n  \"\""))
    }

    /// 今のフォルダが消されているとき。「/」の直下と取り違えない
    func testDeletedCurrentDirectory() {
        let r = CopyCommand.resolve(["tmp", "/tmp"], currentDirectory: "")
        XCTAssertEqual(r.files, ["/tmp"])
        XCTAssertEqual(r.missing, ["tmp"])
    }

    func testSymbolicLinks() throws {
        let real = try file("real/deep/a.txt")
        try file("real/b.txt")
        try fm.createSymbolicLink(atPath: dir + "/link", withDestinationPath: "real/deep")
        try fm.createSymbolicLink(atPath: dir + "/real/a-link", withDestinationPath: real)
        try fm.createSymbolicLink(atPath: dir + "/broken", withDestinationPath: "none")
        // リンクは解かずに、指定された場所のまま渡す
        XCTAssertEqual(CopyCommand.resolve(["link/a.txt"], currentDirectory: dir).files, [dir + "/link/a.txt"])
        // 「..」は、リンクの先のフォルダから戻る
        XCTAssertEqual(CopyCommand.resolve(["link/../b.txt"], currentDirectory: dir).files, [dir + "/real/b.txt"])
        XCTAssertEqual(CopyCommand.resolve(["link/../a-link"], currentDirectory: dir).files, [dir + "/real/a-link"])
        XCTAssertEqual(CopyCommand.resolve(["broken"], currentDirectory: dir).missing, ["broken"])
    }

    func testVersion() throws {
        let command = try file("X.app/Contents/Helpers/clippeek")
        try (["CFBundleShortVersionString": "1.2.3"] as NSDictionary).write(to: URL(fileURLWithPath: dir + "/X.app/Contents/Info.plist"))
        try fm.createSymbolicLink(atPath: dir + "/clippeek", withDestinationPath: command)
        XCTAssertEqual(CopyCommand.version(executable: dir + "/clippeek"), "1.2.3")
        XCTAssertNil(CopyCommand.version(executable: dir + "/none"))
    }

    // MARK: リンク

    /// 空白・引用符・日本語を含む場所のアプリ
    private func link() throws -> CommandLink {
        CommandLink(name: "clippeek", target: try file("It's \"私の\" $HOME.app/Contents/Helpers/clippeek"), directory: dir + "/usr local/bin")
    }

    func testInstallAndRemove() throws {
        let link = try link()
        XCTAssertEqual(link.state, .notInstalled)
        XCTAssertEqual(try sh(link.installScript()), 0)
        XCTAssertEqual(link.state, .ready)
        XCTAssertNotEqual(try sh(link.installScript()), 0, "すでにあれば作らない")
        XCTAssertEqual(try sh(link.removeScript()), 0)
        XCTAssertEqual(link.state, .notInstalled)
        XCTAssertTrue(fm.fileExists(atPath: link.target), "取り除くのはリンクだけ")
    }

    /// 濁点の表し方が違うリンク（ターミナルで手で作ったときなど）も取り除ける
    func testRemovesLinkWithDifferentNormalization() throws {
        let link = CommandLink(name: "clippeek", target: try file("アプリ.app/Contents/Helpers/clippeek").decomposedStringWithCanonicalMapping, directory: dir)
        for form in [link.target.precomposedStringWithCanonicalMapping, link.target.decomposedStringWithCanonicalMapping] {
            XCTAssertEqual(symlink(form, link.path), 0)
            XCTAssertEqual(link.state, .ready)
            XCTAssertEqual(try sh(link.removeScript()), 0)
            XCTAssertEqual(link.state, .notInstalled)
        }
    }

    func testNeverTouchesOthers() throws {
        let link = try link()
        let other = try file("other/clippeek")
        let folder = (link.path as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        func check(_ expected: CommandLink.State, line: UInt = #line) throws {
            XCTAssertEqual(link.state, expected, line: line)
            XCTAssertNil(link.manualCommand(for: link.state), line: line)
            XCTAssertNotEqual(try sh(link.installScript()), 0, line: line)
            XCTAssertNotEqual(try sh(link.installScript(replacing: link.target)), 0, line: line)
            XCTAssertNotEqual(try sh(link.removeScript()), 0, line: line)
            XCTAssertEqual(link.state, expected, line: line)
            try fm.removeItem(atPath: link.path)
        }
        // ファイル、フォルダ（ln -s は中にリンクを作ってしまう）、別のものへのリンク、行き先のない別のリンク、別の場所の ClipPeek
        try Data().write(to: URL(fileURLWithPath: link.path))
        try check(.other(destination: nil))
        try fm.createDirectory(atPath: link.path, withIntermediateDirectories: true)
        XCTAssertNotEqual(try sh(link.installScript()), 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: link.path), [])
        try check(.other(destination: nil))
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: other)
        try check(.other(destination: other))
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "/none/clippeek")
        try check(.other(destination: "/none/clippeek"))
        let copy = try file("Copy.app/Contents/Helpers/clippeek")
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: copy)
        try check(.other(destination: copy))
    }

    func testBrokenLinkIsReplaced() throws {
        let link = try link()
        let old = "/none/Old Place/ClipPeek.app/Contents/Helpers/clippeek"
        try fm.createDirectory(atPath: (link.path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: old)
        XCTAssertEqual(link.state, .broken(destination: old))
        XCTAssertEqual(try sh(link.installScript(replacing: old)), 0)
        XCTAssertEqual(link.state, .ready)
    }

    func testManualCommandAndQuoting() {
        let link = CommandLink(name: "clippeek", target: "/Applications/ClipPeek.app/Contents/Helpers/clippeek")
        XCTAssertEqual(link.manualCommand(for: .notInstalled),
                       "sudo mkdir -p /usr/local/bin && sudo ln -s /Applications/ClipPeek.app/Contents/Helpers/clippeek /usr/local/bin/clippeek")
        XCTAssertEqual(link.manualCommand(for: .ready), "sudo rm /usr/local/bin/clippeek")
        XCTAssertEqual(CommandLink.shellQuoted("it's"), #"'it'\''s'"#)
        XCTAssertEqual(CommandLink.administratorAppleScript(#"echo "a\b""#, prompt: "p"),
                       #"do shell script "echo \"a\\b\"" with prompt "p" with administrator privileges"#)
    }

    func testTemporaryLocation() {
        XCTAssertTrue(CommandLink.isTemporary(appPath: "/private/var/folders/x/T/AppTranslocation/1/d/ClipPeek.app", isReadOnlyVolume: true))
        XCTAssertTrue(CommandLink.isTemporary(appPath: "/Volumes/ClipPeek 1.0.0/ClipPeek.app", isReadOnlyVolume: true))
        XCTAssertFalse(CommandLink.isTemporary(appPath: "/Volumes/SSD/ClipPeek.app", isReadOnlyVolume: false))
        XCTAssertFalse(CommandLink.isTemporary(appPath: "/Applications/ClipPeek.app", isReadOnlyVolume: false))
    }
}
