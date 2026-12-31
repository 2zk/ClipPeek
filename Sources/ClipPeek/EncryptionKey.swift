import AppKit
import CryptoKit
import Security

/// ClipPeek のデータを置く場所（~/Library/Application Support/ClipPeek）
enum AppPaths {
    static var dataDirectory: URL {
        #if DEBUG
        if TestRun.isActive { return TestRun.dataDirectory }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipPeek", isDirectory: true)
    }
}

// MARK: - 暗号化の鍵

/// 履歴を暗号化する鍵（SPEC 10 章）。
/// Apple の正式な署名（チーム ID あり）のときはキーチェーンに置く。
/// 自己署名（開発用と配布版）ではキーチェーンの項目がビルドごとのハッシュで縛られ、
/// ビルドし直したりアップデートしたりするたびに確認が出るため、権限 600 のファイルに置く。
enum EncryptionKey {
    /// 鍵が取れないと、起動している間ずっと何も保存できない。一時的な失敗かもしれないので、少し待って 2 回まで試し直す
    static func loadOrCreate() throws -> SymmetricKey {
        for wait in [0.2, 0.5] {
            do { return try loadOnce() } catch where !isPermanent(error) {
                NSLog("ClipPeek: 鍵を取れませんでした。試し直します: \(error)")
                Thread.sleep(forTimeInterval: wait)
            }
        }
        return try loadOnce()
    }

    /// 試し直しても直らない失敗（鍵が壊れている、キーチェーンの確認を断った）。何度も確認を出さない
    private static func isPermanent(_ error: Error) -> Bool {
        if (error as? CocoaError)?.code == .fileReadCorruptFile { return true }
        let e = error as NSError
        return e.domain == NSOSStatusErrorDomain && [errSecUserCanceled, errSecAuthFailed].contains(OSStatus(e.code))
    }

    private static func loadOnce() throws -> SymmetricKey {
        #if DEBUG
        if TestRun.isActive { return try FileKey.loadOrCreate() } // 試験からキーチェーンに触れない
        #endif
        if CodeSigning.teamIdentifier != nil {
            return try KeychainKey.loadOrCreate()
        }
        return try FileKey.loadOrCreate()
    }
}

enum CodeSigning {
    static var teamIdentifier: String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

enum FileKey {
    static func loadOrCreate() throws -> SymmetricKey {
        let dir = AppPaths.dataDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("dev-key")
        // 鍵があるのに読めないときは、作り直さずに止める（上書きすると、保存した履歴を二度と開けなくなる）
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            guard data.count == 32 else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path]) }
            excludeFromBackup(url)
            return SymmetricKey(data: data)
        }
        let key = SymmetricKey(size: .bits256)
        // 初めから権限 600 で、まだ無いときだけ作る（O_EXCL）。作ってから権限を変えると短い間ほかの人に読め、
        // 「無いのを確かめてから作る」と、その間に作られた鍵を上書きして、その鍵で保存したデータを開けなくなるため
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            // 確かめた後に作られていた: そちらを使う
            if errno == EEXIST { return try loadOrCreate() }
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let bytes = key.withUnsafeBytes { Data($0) }
        let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        let synced = fsync(fd) == 0
        close(fd)
        guard written == bytes.count, synced else {
            // 書きかけの鍵を残さない（次の起動で「壊れた鍵」として止まらないように）
            unlink(url.path)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        excludeFromBackup(url)
        return key
    }

    /// 鍵を Time Machine などのバックアップから外す。暗号化した履歴と同じバックアップに鍵が入ると、
    /// バックアップを手に入れた人が履歴を復号できてしまうため。キーチェーンに置くときの
    /// kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly（ほかの Mac へは移らない）と同じ扱いになる。
    /// 前に作った鍵にも付くよう、読むたびに付ける（付いていれば何も変わらない）
    private static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do { try url.setResourceValues(values) } catch {
            NSLog("ClipPeek: 鍵をバックアップから外せませんでした（\(error.localizedDescription)）")
        }
    }
}

enum KeychainKey {
    static let service = "io.github.2zk.ClipPeek"
    static let account = "history-encryption-key"

    static func loadOrCreate() throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, data.count == 32 else {
                throw CocoaError(.fileReadCorruptFile) // 長さの違う鍵は使わず、作り直しもしない
            }
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: L("ClipPeek 履歴の暗号化キー", "ClipPeek history encryption key"),
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
        }
        return key
    }
}
