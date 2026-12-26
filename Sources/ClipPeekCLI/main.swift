import AppKit
import ClipPeekCore

// ターミナルから、ファイルをクリップボードに入れるコマンド（SPEC 5.10）。
// アプリとは通信せず、履歴にも触れない。履歴には、動いている ClipPeek が普段のコピーと同じように記録する

let english = !(Locale.preferredLanguages.first ?? "ja").hasPrefix("ja")
let name = CommandLine.arguments.first.map { ($0 as NSString).lastPathComponent } ?? "clippeek"

func write(_ text: Bilingual, to file: FileHandle) {
    file.write(Data(((english ? text.en : text.ja) + "\n").utf8))
}

/// ClipPeek から貼るとき（ItemWriter）と同じ形で書く
func copy(_ files: [String]) -> Bool {
    let items = files.map { path in
        let item = NSPasteboardItem()
        item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
        item.setString((path as NSString).lastPathComponent, forType: .string)
        return item
    }
    let pb = NSPasteboard.general
    pb.clearContents()
    let written = pb.writeObjects(items), change = pb.changeCount
    guard written, waitUntilWritten(items.count, change: change) else {
        // 一部だけが入ったままにしない。その間に別のものがコピーされていたら触らない
        if pb.changeCount == change { pb.clearContents() }
        return false
    }
    return true
}

// ファイルへの参照は、writeObjects から戻った後も、macOS が裏で渡し続けている。すぐに終わると、残りが失われる
// （3 件以上でほぼ毎回欠けた）。自分で読み返しても手元の控えが返るだけなので、自分をもう一度起動して、
// ほかのアプリから見える中身で確かめる。見るのは型だけなので、クリップボードの読み取りの許可は求められない

let verifyKey = "CLIPPEEK_VERIFY"

func waitUntilWritten(_ count: Int, change: Int) -> Bool {
    guard let me = Bundle.main.executableURL else { return false }
    let deadline = Date().addingTimeInterval(5)
    repeat {
        let p = Process()
        p.executableURL = me
        p.environment = ProcessInfo.processInfo.environment.merging([verifyKey: "\(getpid()) \(count) \(change)"]) { $1 }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        if p.terminationStatus == 0 { return true }
        usleep(20_000)
    } while Date() < deadline
    return false
}

/// 確かめる側。すべての参照が見えれば true。その間に別のものがコピーされていたら、もう確かめるものはない
func isWritten(_ count: Int, change: Int) -> Bool {
    let pb = NSPasteboard.general
    guard pb.changeCount == change else { return true }
    return (pb.pasteboardItems ?? []).filter { $0.types.contains(.fileURL) }.count == count
}

let request = ProcessInfo.processInfo.environment[verifyKey]?.split(separator: " ").compactMap { Int($0) } ?? []
// 自分が起動したときだけ（親が合うとき）。利用者の環境にたまたま同じ名前があっても、普段どおり動く
if request.count == 3, request[0] == Int(getppid()) {
    alarm(2) // 応答がなくても、親を待たせ続けない
    exit(isWritten(request[1], change: request[2]) ? 0 : 1)
}

switch CopyCommand.parse(Array(CommandLine.arguments.dropFirst())) {
case .help:
    write(CopyCommand.usage(name), to: .standardOutput)
case .version:
    let version = Bundle.main.executablePath.flatMap(CopyCommand.version) ?? "?"
    write(Bilingual("\(name) \(version)", "\(name) \(version)"), to: .standardOutput)
case .invalid(let reason):
    if let reason { write(reason, to: .standardError) }
    write(CopyCommand.usage(name), to: .standardError)
    exit(CopyCommand.usageError)
case .copy(let paths):
    // すべて見つかったときだけ、クリップボードに触れる
    let found = CopyCommand.resolve(paths, currentDirectory: FileManager.default.currentDirectoryPath)
    guard found.missing.isEmpty else {
        write(CopyCommand.notFound(found.missing), to: .standardError)
        exit(CopyCommand.failure)
    }
    guard copy(found.files) else {
        write(CopyCommand.writeFailed, to: .standardError)
        exit(CopyCommand.failure)
    }
    write(CopyCommand.copied(found.files.count), to: .standardOutput)
}
