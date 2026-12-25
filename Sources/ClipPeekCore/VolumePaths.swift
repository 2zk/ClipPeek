import Foundation

/// 確かめるだけで長く待たされうる場所か（外付け・ネットワーク上のディスク）を、パスだけで見分ける
public enum VolumePaths {
    /// mounts: いまマウントしている場所。起動ディスク以外のマウントの下にあれば true。
    /// すでに外したディスクのパスは、起動ディスクの上の「ないファイル」としてすぐに確かめられるので false になる
    public static func mayBlock(_ path: String, mounts: [String]) -> Bool {
        let path = (path as NSString).standardizingPath
        let mount = mounts.filter { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        guard let mount else { return false }
        return !(mount == "/" || mount == "/System/Volumes" || mount.hasPrefix("/System/Volumes/"))
    }
}
