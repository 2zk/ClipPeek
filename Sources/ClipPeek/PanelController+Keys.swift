import AppKit
import Carbon.HIToolbox
import ClipPeekCore

extension PanelController {
    // MARK: - キー操作（SPEC 12.2）

    func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(e.keyCode)
        let searchEmpty = searchField.stringValue.isEmpty
        let chars = e.charactersIgnoringModifiers ?? ""

        // ⌘ / ⌃ と数字
        if let digit = Int(chars), chars.count == 1 {
            let n = digit == 0 ? 10 : digit
            if mods == .command {
                if let r = row(forNumber: n) {
                    selectRows([r])
                    activate(.normal)
                }
                return true
            }
            if mods == .control {
                // タブは ⌃1〜⌃9（⌃0 は使わない）
                if digit != 0, n <= PanelTab.all.count { tabClicked(n - 1) }
                return true
            }
        }

        // 複数のファイルを選んで Quick Look を開いているときの ←→ は、選択はそのままで Quick Look の中を順に見る（Finder と同じ。SPEC 6.4）
        if quickLookVisible, mods.isEmpty, quickLook.urls.count > 1, code == kVK_LeftArrow || code == kVK_RightArrow {
            QuickLookOwnership.step(code == kVK_RightArrow ? 1 : -1, count: quickLook.urls.count)
            return true
        }

        switch (code, mods) {
        case (kVK_LeftArrow, []) where gridActive && searchEmpty: move(-1, extend: false); return true
        case (kVK_RightArrow, []) where gridActive && searchEmpty: move(1, extend: false); return true
        case (kVK_LeftArrow, [.shift]) where gridActive && searchEmpty: move(-1, extend: true); return true
        case (kVK_RightArrow, [.shift]) where gridActive && searchEmpty: move(1, extend: true); return true
        case (kVK_DownArrow, []) where gridActive: move(gridColumns, extend: false); return true
        case (kVK_UpArrow, []) where gridActive: move(-gridColumns, extend: false); return true
        case (kVK_DownArrow, [.shift]) where gridActive: move(gridColumns, extend: true); return true
        case (kVK_UpArrow, [.shift]) where gridActive: move(-gridColumns, extend: true); return true
        // スニペットタブでは、→ でフォルダに入り、← でフォルダの一覧に戻る（SPEC 7.2）
        case (kVK_RightArrow, []) where searchEmpty && showsSnippetTab: openSelectedSnippetFolder(); return true
        case (kVK_LeftArrow, []) where searchEmpty && showsSnippetTab: leaveSnippetFolder(); return true
        case (kVK_DownArrow, []): move(1, extend: false); return true
        case (kVK_UpArrow, []): move(-1, extend: false); return true
        case (kVK_DownArrow, [.shift]): move(1, extend: true); return true
        case (kVK_UpArrow, [.shift]): move(-1, extend: true); return true
        case (kVK_Tab, []): move(1, extend: false); return true
        case (kVK_Tab, [.shift]): move(-1, extend: false); return true
        case (kVK_Tab, [.control]): cycleTab(1); return true
        case (kVK_Tab, [.control, .shift]): cycleTab(-1); return true
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): activate(.normal); return true
        case (kVK_Return, [.shift]), (kVK_ANSI_KeypadEnter, [.shift]):
            perform(insertsIntoEditor ? .plain : model.settings.shiftReturn); return true
        case (kVK_Return, [.option]), (kVK_ANSI_KeypadEnter, [.option]):
            // エディタに入れるときは、順番に貼るを使えない（SPEC 4.6）
            if !insertsIntoEditor { perform(model.settings.optionReturn) }
            return true
        case (kVK_Return, [.control]), (kVK_ANSI_KeypadEnter, [.control]): showContextMenuForSelection(); return true
        case (kVK_Escape, []):
            // 見せる用意をしている途中なら、それをやめる
            if quickLookWanted {
                closeQuickLook()
            } else if !searchEmpty {
                searchField.stringValue = ""
                reload(selectFirst: true)
            } else if searchAll {
                // すべてのタブからの検索をやめて、元のタブに戻る
                setSearchScope(all: false)
            } else if !fixed {
                close()
            }
            return true
        case (kVK_Space, []) where searchEmpty:
            // 押しっぱなしで、開け閉めを繰り返さない
            if !e.isARepeat { togglePreview() }
            return true
        case (kVK_ANSI_Y, [.command]):
            if !e.isARepeat { togglePreview() }
            return true
        case (kVK_ANSI_C, [.command]):
            if let editor = window.firstResponder as? NSTextView, editor.selectedRange().length > 0 { return false }
            copySelection(); return true
        case (kVK_ANSI_C, [.command, .option]): copyPaths(); return true
        case (kVK_ANSI_P, [.command]): togglePin(); return true
        case (kVK_ANSI_E, [.command]): openInEditor(); return true
        case (kVK_ANSI_N, [.command]):
            guard !insertMode else { return true }
            let target = currentPasteTarget
            let from = window.frame
            closeUnlessFixed()
            EditorController.shared.openNew(target: target, from: from)
            return true
        case (kVK_ANSI_L, [.command]): toggleFixed(); return true
        case (kVK_ANSI_J, [.command]): showMoreMenu(); return true
        // macOS の標準のキー: ⌘, で設定、⌘W で閉じる（固定中は位置を覚えたまま隠す）
        case (kVK_ANSI_Comma, [.command]): WindowManager.shared.showSettings(from: window.frame); return true
        case (kVK_ANSI_W, [.command]):
            if fixed { hideWhileFixed() } else { close() }
            return true
        case (kVK_ANSI_F, [.command]): setSearchScope(all: false); return true
        case (kVK_ANSI_F, [.command, .shift]): setSearchScope(all: true); return true
        case (kVK_ANSI_F, [.command, .option]): showFilterMenu(); return true
        case (kVK_ANSI_Slash, [.command]), (kVK_ANSI_Slash, [.command, .shift]): showKeyHelp(); return true
        case (kVK_ANSI_Z, [.command]):
            // ⌘Z は、検索欄への入力と項目の削除・ゴミ箱を、行った順に新しいものから取り消す（SPEC 5.9）。
            // 最後の入力より後に削除などをしていれば、そちらを先に戻す。そうでなければ検索欄の入力を戻す。
            // ゴミ箱に入れている途中は、まだ記録がなく順番がわからないので、undoLast で断る
            guard searchEmpty || !FolderService.shared.trashing.isEmpty || (model.undoJournal.newestSerial ?? 0) > (searchEditSerials.last ?? 0) else {
                undoingSearch = true
                // 取り消すものがなく変化が起きなかったときに、次の入力を取り消しと数えないよう戻す
                DispatchQueue.main.async { [weak self] in self?.undoingSearch = false }
                return false
            }
            undoLast()
            return true
        case (kVK_Delete, [.command]):
            // 検索欄に文字があるときは、macOS の入力欄と同じく検索欄の文字を消す（SPEC 5.9）
            guard searchEmpty else { return false }
            deleteFromKey(e); return true
        case (kVK_Delete, [.command, .shift]): deleteFromKey(e); return true
        // フォルダタブでは、検索欄が空のとき ⌘A で一覧をすべて選び、Delete だけでもゴミ箱に入れられる（SPEC 6.4）
        case (kVK_ANSI_A, [.command]) where searchEmpty && showsFolderTab: selectAllRows(); return true
        case (kVK_Delete, []) where searchEmpty && showsFolderTab && !insertMode,
             (kVK_ForwardDelete, []) where searchEmpty && showsFolderTab && !insertMode:
            // 検索語を長押しで消し、そのまま続けて届いた分では動かさない
            if !e.isARepeat { trashSelection(alwaysConfirm: true) }
            return true
        default:
            return false
        }
    }

    /// 押しっぱなしで続けて届いた分では、実際のファイルをゴミ箱に入れない（SPEC 6.4）
    private func deleteFromKey(_ e: NSEvent) {
        if e.isARepeat, selectionIsFiles { return }
        deleteSelection()
    }
}
