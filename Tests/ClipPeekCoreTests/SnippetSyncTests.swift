import XCTest
@testable import ClipPeekCore

/// スニペットの同期（SPEC 7.4）
final class SnippetSyncTests: XCTestCase {
    /// ほかの Mac が base から remote に変えて書いたファイルとまとめる（消したものの一覧も、その Mac が書いたとおりに付ける）
    private func merge(base: SnippetLibrary?, local: SnippetLibrary, remote: SnippetLibrary) -> SnippetSync.Result {
        func ids(_ l: SnippetLibrary?) -> [UUID] { (l?.folders ?? []).flatMap { [$0.id] + $0.snippets.map(\.id) } }
        let left = Set(ids(remote))
        return SnippetSync.merge(base: base, local: local, remote: remote, remoteDeleted: ids(base).filter { !left.contains($0) })
    }

    /// 消したものの一覧がないファイル（書き出しのファイルを同期のフォルダに置いたときなど）では、手元のものを消さない
    func testFileWithoutDeletedListNeverDeletes() throws {
        let file = try SnippetSync.readFile(SnippetTransfer.export(remove(base, S3)))
        XCTAssertEqual(file.deleted, [])
        let r = SnippetSync.merge(base: base, local: base, remote: file.library, remoteDeleted: file.deleted)
        XCTAssertNotNil(r.merged.snippet(id: S3))
        XCTAssertTrue(r.changedRemote)
    }

    /// 同期の間に手元が変わったときの重ね直しでも、相手が消したものは消えたままになる
    func testRemergeKeepsRemoteDeletion() {
        let first = merge(base: base, local: base, remote: remove(base, S3))
        let editedMeanwhile = edit(base, S1) { $0.body = "同期の間に変えた" }
        let again = SnippetSync.merge(base: base, local: editedMeanwhile, remote: first.merged, remoteDeleted: first.deleted)
        XCTAssertNil(again.merged.snippet(id: S3))
        XCTAssertEqual(again.merged.snippet(id: S1)?.body, "同期の間に変えた")
    }

    /// スニペットを開けなかった起動の次: 手元と基準は古いまま、ファイルだけが新しい。
    /// ほかの Mac の追加と、手元でまだ送っていない変更の両方を残す（基準まで新しくすると「消した」になる）
    func testStaleLocalAndBaseKeepRemoteAdditions() {
        let a = Snippet(title: "a", body: "1"), added = Snippet(title: "追加", body: "2")
        let f = SnippetFolder(title: "F", snippets: [a])
        let base = SnippetLibrary(folders: [f])
        var local = base, remote = base
        local.updateSnippet(a.id) { $0.body = "手元の変更" }
        remote.folders[0].snippets.append(added)
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.merged.snippet(id: added.id)?.body, "2")
        XCTAssertEqual(r.merged.snippet(id: a.id)?.body, "手元の変更")
        // 基準だけが新しいと、手元で消したことになる（だから、開けない起動では基準を書かない）
        let wrong = merge(base: remote, local: local, remote: remote)
        XCTAssertNil(wrong.merged.snippet(id: added.id))
    }

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }
    let F1 = id(901), F2 = id(902), F3 = id(903)
    let S1 = id(1), S2 = id(2), S3 = id(3), S4 = id(4), S5 = id(5)

    func s(_ id: UUID, _ title: String, _ body: String = "本文", shortcut: KeyShortcut? = nil) -> Snippet {
        Snippet(id: id, title: title, body: body, shortcut: shortcut)
    }

    /// F1: [S1, S2, S3]、F2: [S4]
    var base: SnippetLibrary {
        SnippetLibrary(folders: [
            SnippetFolder(id: F1, title: "あいさつ", snippets: [s(S1, "a"), s(S2, "b"), s(S3, "c")]),
            SnippetFolder(id: F2, title: "署名", snippets: [s(S4, "d")]),
        ])
    }

    func titles(_ lib: SnippetLibrary) -> [String] {
        lib.folders.map { f in f.title + ":" + f.snippets.map(\.title).joined(separator: ",") }
    }

    func edit(_ lib: SnippetLibrary, _ id: UUID, _ change: (inout Snippet) -> Void) -> SnippetLibrary {
        var lib = lib
        for fi in lib.folders.indices {
            for si in lib.folders[fi].snippets.indices where lib.folders[fi].snippets[si].id == id {
                change(&lib.folders[fi].snippets[si])
            }
        }
        return lib
    }

    func remove(_ lib: SnippetLibrary, _ id: UUID) -> SnippetLibrary {
        var lib = lib
        for fi in lib.folders.indices { lib.folders[fi].snippets.removeAll { $0.id == id } }
        lib.folders.removeAll { $0.id == id }
        return lib
    }

    func testNoChanges() {
        let r = merge(base: base, local: base, remote: base)
        XCTAssertEqual(r.merged, base)
        XCTAssertEqual(r.conflicts, 0)
        XCTAssertFalse(r.changedLocal)
        XCTAssertFalse(r.changedRemote)
    }

    func testOneSidedChangeIsTaken() {
        let local = edit(base, S2) { $0.body = "手元で変えた" }
        let r = merge(base: base, local: local, remote: base)
        XCTAssertEqual(r.merged, local)
        XCTAssertFalse(r.changedLocal)
        XCTAssertTrue(r.changedRemote)

        let remote = edit(base, S2) { $0.enabled = false; $0.raw = true }
        let q = merge(base: base, local: base, remote: remote)
        XCTAssertEqual(q.merged, remote)
        XCTAssertTrue(q.changedLocal)
        XCTAssertFalse(q.changedRemote)
        XCTAssertEqual(q.conflicts, 0)
    }

    func testChangesToDifferentSnippetsAreCombined() {
        let local = edit(base, S1) { $0.body = "L" }
        let remote = edit(base, S3) { $0.rtf = Data([1]) }
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.merged.snippet(id: S1)?.body, "L")
        XCTAssertEqual(r.merged.snippet(id: S3)?.rtf, Data([1]))
        XCTAssertTrue(r.changedLocal)
        XCTAssertTrue(r.changedRemote)
    }

    func testSameChangeOnBothSidesIsNotAConflict() {
        let both = edit(base, S1) { $0.body = "同じ" }
        let r = merge(base: base, local: both, remote: both)
        XCTAssertEqual(r.merged, both)
        XCTAssertEqual(r.conflicts, 0)
    }

    func testConflictKeepsLocalAndAddsRemoteCopy() {
        let local = edit(base, S2) { $0.body = "手元" }
        let remote = edit(base, S2) { $0.body = "別の Mac"; $0.imagePNG = Data([9]) }
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.conflicts, 1)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,b（別の Mac）,c", "署名:d"])
        let snippets = r.merged.folders[0].snippets
        XCTAssertEqual(snippets[1].id, S2)
        XCTAssertEqual(snippets[1].body, "手元")
        XCTAssertNotEqual(snippets[2].id, S2)
        XCTAssertEqual(snippets[2].body, "別の Mac")
        XCTAssertEqual(snippets[2].imagePNG, Data([9]))
        XCTAssertTrue(r.changedLocal)
        XCTAssertTrue(r.changedRemote)
        // 同じ食い違いなら、同じ id になる
        XCTAssertEqual(merge(base: base, local: local, remote: remote).merged, r.merged)
    }

    func testConflictCopyGoesToLocalFolderWhenMovedRemotely() {
        let local = edit(base, S2) { $0.body = "手元" }
        var remote = remove(base, S2)
        remote.folders[1].snippets.append(Snippet(id: S2, title: "b", body: "本文"))
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.conflicts, 1)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,b（別の Mac）,c", "署名:d"])
    }

    func testConflictConvergesAcrossTwoMacs() {
        let a = edit(base, S2) { $0.body = "Mac A" }
        let b = edit(base, S2) { $0.body = "Mac B" }
        // Mac A が先にまとめてファイルに書く（ファイルには Mac B の版）
        let first = merge(base: base, local: a, remote: b)
        XCTAssertEqual(first.conflicts, 1)
        // Mac B は、まとめた結果をファイルから読む
        let second = merge(base: base, local: b, remote: first.merged)
        XCTAssertEqual(second.conflicts, 0)
        XCTAssertEqual(second.merged, first.merged)
        XCTAssertFalse(second.changedRemote)
    }

    func testDeletedOnOneSideAndUnchangedOnOtherIsDeleted() {
        let local = remove(base, S1)
        let r = merge(base: base, local: local, remote: base)
        XCTAssertEqual(r.merged, local)
        XCTAssertTrue(r.changedRemote)
        let q = merge(base: base, local: base, remote: remove(base, S3))
        XCTAssertEqual(titles(q.merged), ["あいさつ:a,b", "署名:d"])
        XCTAssertTrue(q.changedLocal)
    }

    func testDeletedOnOneSideButChangedOnOtherIsKept() {
        let r = merge(base: base, local: remove(base, S1), remote: edit(base, S1) { $0.body = "変えた" })
        XCTAssertEqual(r.merged.snippet(id: S1)?.body, "変えた")
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,c", "署名:d"])
        let q = merge(base: base, local: edit(base, S1) { $0.title = "A" }, remote: remove(base, S1))
        XCTAssertEqual(q.merged.snippet(id: S1)?.title, "A")
        XCTAssertEqual(q.conflicts, 0)
    }

    func testAddedOnEitherSide() {
        var local = base
        local.folders[0].snippets.insert(s(S5, "手元で追加"), at: 1)
        var remote = base
        remote.folders[1].snippets.insert(s(Self.id(6), "別の Mac で追加"), at: 0)
        remote.folders.append(SnippetFolder(id: F3, title: "新しいフォルダ", snippets: [s(Self.id(7), "x")]))
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,手元で追加,b,c", "署名:別の Mac で追加,d", "新しいフォルダ:x"])
        XCTAssertEqual(r.conflicts, 0)
    }

    func testFirstSyncWithoutBase() {
        let local = SnippetLibrary(folders: [SnippetFolder(id: F1, title: "共通", snippets: [s(S1, "同じ"), s(S2, "違う", "手元")]),
                                             SnippetFolder(id: F2, title: "手元だけ", snippets: [s(S3, "l")])])
        let remote = SnippetLibrary(folders: [SnippetFolder(id: F1, title: "共通", snippets: [s(S1, "同じ"), s(S2, "違う", "別")]),
                                              SnippetFolder(id: F3, title: "別だけ", snippets: [s(S4, "r")])])
        let r = merge(base: nil, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["共通:同じ,違う,違う（別の Mac）", "手元だけ:l", "別だけ:r"])
        XCTAssertEqual(r.merged.folders[0].snippets[1].body, "手元")
        XCTAssertEqual(r.merged.folders[0].snippets[2].body, "別")
        XCTAssertEqual(r.conflicts, 1)
        // ファイルがまだ空
        let empty = merge(base: nil, local: local, remote: SnippetLibrary())
        XCTAssertEqual(empty.merged, local)
        XCTAssertFalse(empty.changedLocal)
        XCTAssertTrue(empty.changedRemote)
    }

    func testMovingSnippetToAnotherFolder() {
        var remote = remove(base, S2)
        remote.folders[1].snippets.insert(s(S2, "b"), at: 0)
        let r = merge(base: base, local: base, remote: remote)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,c", "署名:b,d"])
        // 手元で移し、別の Mac でほかを変えた
        var local = remove(base, S1)
        local.folders[1].snippets.append(s(S1, "a"))
        let q = merge(base: base, local: local, remote: edit(base, S3) { $0.body = "x" })
        XCTAssertEqual(titles(q.merged), ["あいさつ:b,c", "署名:d,a"])
    }

    func testDeletedFolderIsKeptWhenOtherSideChangedItsSnippets() {
        var local = base
        local.folders.remove(at: 1)
        var remote = edit(base, S4) { $0.body = "変えた" }
        remote.folders[1].snippets.append(s(S5, "追加"))
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,c", "署名:d,追加"])
        // 変えていないスニペットだけ消える
        var remote2 = base
        remote2.folders[1].snippets.append(s(S5, "追加"))
        let q = merge(base: base, local: local, remote: remote2)
        XCTAssertEqual(titles(q.merged), ["あいさつ:a,b,c", "署名:追加"])
    }

    func testDeletedFolderWithUnchangedSnippetsIsDeleted() {
        let r = merge(base: base, local: base, remote: remove(base, F2))
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,c"])
    }

    func testFolderFieldsAreMergedSeparately() {
        var local = base
        local.folders[0].title = "新しい名前"
        var remote = base
        remote.folders[0].enabled = false
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.merged.folders[0].title, "新しい名前")
        XCTAssertFalse(r.merged.folders[0].enabled)
        XCTAssertEqual(r.conflicts, 0)
        // 両方で名前を変えたら手元
        var remote2 = base
        remote2.folders[0].title = "別の名前"
        XCTAssertEqual(merge(base: base, local: local, remote: remote2).merged.folders[0].title, "新しい名前")
    }

    func testOrderUsesLocalWhenReorderedLocally() {
        var local = base
        local.folders[0].snippets.reverse()
        local.folders.reverse()
        var remote = base
        remote.folders[0].snippets.swapAt(0, 1)
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["署名:d", "あいさつ:c,b,a"])
    }

    func testOrderUsesRemoteWhenNotReorderedLocally() {
        var local = base
        local.folders[0].snippets.append(s(S5, "追加"))
        var remote = base
        remote.folders[0].snippets.reverse()
        remote.folders.reverse()
        let r = merge(base: base, local: local, remote: remote)
        // 手元で足したものは、手元で直前にあったもの（c）の後ろ
        XCTAssertEqual(titles(r.merged), ["署名:d", "あいさつ:c,追加,b,a"])
    }

    func testAddedItemsPlacedNextToTheirNeighbors() {
        var local = base
        local.folders[0].snippets.swapAt(1, 2) // a, c, b
        var remote = base
        remote.folders[0].snippets.insert(s(S5, "先頭に追加"), at: 0)
        remote.folders[0].snippets.insert(s(Self.id(6), "b の後に追加"), at: 3)
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(titles(r.merged), ["あいさつ:先頭に追加,a,c,b,b の後に追加", "署名:d"])
    }

    func testShortcutsAreIgnoredAndKept() {
        let k = KeyShortcut(keyCode: 1, modifiers: KeyShortcut.control, keyLabel: "S")
        var local = edit(base, S1) { $0.shortcut = k }
        local.folders[1].shortcut = k
        let remote = edit(base, S2) { $0.body = "x" }
        let r = merge(base: base, local: local, remote: remote)
        XCTAssertEqual(r.merged.snippet(id: S1)?.shortcut, k)
        XCTAssertEqual(r.merged.folders[1].shortcut, k)
        XCTAssertTrue(r.changedLocal)
        XCTAssertFalse(r.changedRemote)
        // ショートカットだけの違いは変化とみなさない
        let q = merge(base: base, local: local, remote: base)
        XCTAssertFalse(q.changedLocal)
        XCTAssertFalse(q.changedRemote)
        XCTAssertEqual(q.merged, local)
    }

    func testReadWriteKeepsIDsAndDropsShortcuts() throws {
        let k = KeyShortcut(keyCode: 1, modifiers: KeyShortcut.control, keyLabel: "S")
        let lib = edit(base, S1) { $0.shortcut = k; $0.raw = true; $0.rtf = Data([1]) }
        let back = try SnippetSync.read(SnippetSync.write(lib))
        XCTAssertEqual(back, edit(lib, S1) { $0.shortcut = nil })
        XCTAssertThrowsError(try SnippetSync.read(Data("<folders/>".utf8))) {
            XCTAssertEqual($0 as? SnippetTransfer.ImportError, .unreadable)
        }
        XCTAssertEqual(SnippetSync.fileName, "ClipPeek Snippets.json")
    }

    // MARK: 消したものの一覧

    /// ほかの Mac が古い内容でファイルを上書きしても（一覧に載っていなければ）、こちらで足したものは消さない
    func testStaleOverwriteDoesNotDeleteAddedSnippet() {
        var added = base
        added.folders[0].snippets.append(s(S5, "足した"))
        added.folders.append(SnippetFolder(id: F3, title: "空のフォルダ"))
        // 前回こちらが S5 と F3 を書いた（base）。その後、ほかの Mac が古い内容で上書きした（remote）
        let r = SnippetSync.merge(base: added, local: added, remote: base, remoteDeleted: [])
        XCTAssertEqual(r.merged, added)
        XCTAssertFalse(r.changedLocal)
        XCTAssertTrue(r.changedRemote)
        XCTAssertEqual(r.deleted, [])
    }

    func testDeletionListedInFileIsApplied() {
        let r = SnippetSync.merge(base: base, local: base, remote: remove(base, S3), remoteDeleted: [S3])
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b", "署名:d"])
        XCTAssertEqual(r.deleted, [S3])
        XCTAssertFalse(r.changedRemote)
        // 手元で変えていれば残す（一覧からも外す）
        let q = SnippetSync.merge(base: base, local: edit(base, S3) { $0.body = "変えた" }, remote: remove(base, S3), remoteDeleted: [S3])
        XCTAssertEqual(q.merged.snippet(id: S3)?.body, "変えた")
        XCTAssertEqual(q.deleted, [])
        XCTAssertTrue(q.changedRemote)
    }

    func testLocalDeletionIsRecorded() {
        let r = SnippetSync.merge(base: base, local: remove(base, F2), remote: base, remoteDeleted: [])
        XCTAssertEqual(titles(r.merged), ["あいさつ:a,b,c"])
        XCTAssertEqual(Set(r.deleted), [S4, F2])
        XCTAssertTrue(r.changedRemote)
        // 古い形式のファイル（一覧なし）でも、手元で消したものは一覧に入れて書く
        let q = merge(base: base, local: remove(base, S1), remote: base)
        XCTAssertEqual(q.deleted, [S1])
    }

    /// 消したものが古い内容での上書きで戻ってきても、前回書いた一覧から消したと分かる
    func testDeletedSnippetComingBackIsRemovedAgain() {
        let afterDelete = remove(base, S1)
        let r = SnippetSync.merge(base: afterDelete, local: afterDelete, remote: base, remoteDeleted: [], baseDeleted: [S1])
        XCTAssertEqual(r.merged, afterDelete)
        XCTAssertFalse(r.changedLocal)
        XCTAssertTrue(r.changedRemote)
        XCTAssertEqual(r.deleted, [S1])
    }

    func testDeletedListIsLimited() {
        let old = (0..<SnippetSync.deletedLimit).map { Self.id(10_000 + $0) }
        let r = SnippetSync.merge(base: base, local: remove(base, S1), remote: base, remoteDeleted: old)
        XCTAssertEqual(r.deleted.count, SnippetSync.deletedLimit)
        XCTAssertEqual(r.deleted.last, S1)
        XCTAssertFalse(r.deleted.contains(old[0]))
    }

    func testReadWriteKeepsDeletedList() throws {
        let file = try SnippetSync.readFile(SnippetSync.write(base, deleted: [S5, F3]))
        XCTAssertEqual(file, SnippetSync.File(library: base, deleted: [S5, F3]))
        // 書き出し（同期ではない）のファイルには入れない。読むと一覧は空になる
        let exported = try SnippetTransfer.export(base)
        XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains("deleted"))
        XCTAssertEqual(try SnippetSync.readFile(exported).deleted, [])
    }

    /// Snippet に項目を足したのに同期や読み込みの写しに足し忘れると、その項目が黙って消える。
    /// ここの数が合わなくなったら、SnippetSync の SnippetRecord にも足し、下の full に既定でない値を入れる
    func testSyncAndImportKeepEveryField() throws {
        let full = Snippet(title: "題", body: "本文", enabled: false, shortcut: KeyShortcut(keyCode: 0, modifiers: KeyShortcut.control, keyLabel: "a"),
                           raw: true, rtf: Data([1]), imagePNG: Data([2]))
        XCTAssertEqual(Mirror(reflecting: full).children.count, 8)
        let lib = SnippetLibrary(folders: [SnippetFolder(title: "F", snippets: [full])])
        XCTAssertEqual(SnippetSync.merge(base: nil, local: lib, remote: SnippetLibrary(), remoteDeleted: []).merged, lib)
        // 読み込みでは、id を振り直してショートカットを外すだけ
        var imported = try XCTUnwrap(SnippetTransfer.importing(SnippetTransfer.export(lib)).first?.snippets.first)
        XCTAssertNotEqual(imported.id, full.id)
        XCTAssertNil(imported.shortcut)
        imported.id = full.id
        imported.shortcut = full.shortcut
        XCTAssertEqual(imported, full)
    }

    /// 足す版の id は、版の違う Mac やほかの OS の版と同じでなければならない。0.11.0 が作った id で固定する。
    /// ここが落ちたら、値を直さずに、書き方（copyIDData）を元に戻す
    func testCopyIDStaysTheSameAcrossVersions() throws {
        let samples: [(original: String, copy: String, record: String)] = [
            // S02-japanese
            ("AAAAAAAA-BBBB-4CCC-8DDD-0000000000A1", "22406D58-6A8A-8968-A55D-3597DB861466",
             #"{"body":"お世話になっております。𠮷野家、髙橋、①㈱","enabled":true,"folderID":"AAAAAAAA-BBBB-4CCC-8DDD-0000000000F1","raw":false,"title":"お礼の返信"}"#),
            // S04-slash
            ("AAAAAAAA-BBBB-4CCC-8DDD-0000000000A1", "F5FBD5FF-2084-859B-9294-FF0A409C3BD2",
             #"{"body":"https:\/\/example.com\/a\/b","enabled":true,"folderID":"AAAAAAAA-BBBB-4CCC-8DDD-0000000000F1","raw":false,"title":"a\/b"}"#),
            // S05-u000b
            ("AAAAAAAA-BBBB-4CCC-8DDD-0000000000A1", "0A110C85-76A0-8B28-82CA-FB6669C72DAC",
             #"{"body":"\u000ba\u000bb\u000b","enabled":true,"folderID":"AAAAAAAA-BBBB-4CCC-8DDD-0000000000F1","raw":false,"title":"title"}"#),
            // S06-both
            ("AAAAAAAA-BBBB-4CCC-8DDD-0000000000A1", "B2983ABD-D15C-8ACE-8F8F-F121CD8ACBCB",
             #"{"body":"dummy","enabled":true,"folderID":"AAAAAAAA-BBBB-4CCC-8DDD-0000000000F1","imagePNG":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==","raw":false,"rtf":"e1xydGYxXGFuc2lcYiBkdW1teVxiMH0=","title":"t"}"#),
            // S07-empty-title
            ("AAAAAAAA-BBBB-4CCC-8DDD-0000000000A1", "6800E879-580A-887D-AA41-8F5147E8EE32",
             #"{"body":"body","enabled":true,"folderID":"AAAAAAAA-BBBB-4CCC-8DDD-0000000000F1","raw":false,"title":""}"#),
        ]
        for s in samples {
            let record = try JSONDecoder().decode(SnippetSync.SnippetRecord.self, from: Data(s.record.utf8))
            XCTAssertEqual(String(decoding: SnippetSync.copyIDData(record), as: UTF8.self), s.record)
            XCTAssertEqual(SnippetSync.copyID(of: try XCTUnwrap(UUID(uuidString: s.original)), record).uuidString, s.copy)
        }
    }
}
