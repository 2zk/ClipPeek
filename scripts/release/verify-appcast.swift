// 更新情報に書いた版・場所・大きさと、更新ファイルとリリースノートの署名を、公開鍵で確かめる（appcast.sh から使う）
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("エラー: \(message)\n".utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 6 else { fail("引数: <appcast.xml> <ファイルのあるフォルダ> <URL の前の部分> <版> <公開鍵>") }
let folder = URL(fileURLWithPath: args[2]), prefix = args[3], version = args[4]
guard let keyData = Data(base64Encoded: args[5]), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
    fail("公開鍵を読めません")
}
guard let xml = try? XMLDocument(contentsOf: URL(fileURLWithPath: args[1])),
      let items = try? xml.nodes(forXPath: "/rss/channel/item"), items.count == 1, let item = items[0] as? XMLElement else {
    fail("更新情報に、ちょうど 1 つの版が入っていません")
}

func child(_ name: String) -> XMLElement {
    let found = item.elements(forName: name)
    guard found.count == 1 else { fail("更新情報の \(name) が 1 つではありません（\(found.count) 個）") }
    return found[0]
}

func expect(_ name: String, _ wanted: String) {
    let actual = child(name).stringValue ?? ""
    guard actual == wanted else { fail("更新情報の \(name) が違います（期待: \(wanted)、実際: \(actual)）") }
}

/// 書かれた場所と大きさと署名が、ファイルと合うか
func check(_ element: XMLElement, url: String?, file: String) {
    guard url == prefix + file else { fail("場所が違います: \(url ?? "なし")") }
    guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { fail("読めません: \(file)") }
    let length = element.attribute(forName: "length")?.stringValue ?? element.attribute(forName: "sparkle:length")?.stringValue
    guard length == String(data.count) else { fail("大きさが違います: \(file)（\(length ?? "なし")）") }
    guard let text = element.attribute(forName: "sparkle:edSignature")?.stringValue, let signature = Data(base64Encoded: text),
          key.isValidSignature(signature, for: data) else {
        fail("アプリに埋め込んだ公開鍵では、署名を確かめられません: \(file)")
    }
}

expect("sparkle:version", version)
expect("sparkle:shortVersionString", version)
expect("sparkle:minimumSystemVersion", "14.0")
expect("sparkle:hardwareRequirements", "arm64")
let enclosure = child("enclosure")
check(enclosure, url: enclosure.attribute(forName: "url")?.stringValue, file: "ClipPeek-\(version).zip")
let notes = child("sparkle:releaseNotesLink")
check(notes, url: notes.stringValue, file: "ClipPeek-\(version).md")
print("更新情報を確かめました: \(version)")
