import Foundation

/// 記録の一時停止（SPEC 10 章）
public enum PauseState: Equatable, Sendable {
    case none
    /// 次の 1 回だけ記録しない
    case once
    /// この時刻まで記録しない
    case until(Date)
    /// 再開するまで記録しない
    case indefinite

    public func isActive(at now: Date = Date()) -> Bool {
        switch self {
        case .none: return false
        case .until(let d): return d > now
        case .once, .indefinite: return true
        }
    }

    public var isActive: Bool { isActive() }

    /// 起動し直しても続ける一時停止を、保存する文字にする（「再開するまで」と時間を決めたもの）。
    /// 「次の 1 回だけ」と止めていないときは nil（保存したものを消す）
    public var storedValue: String? {
        switch self {
        case .indefinite: return "indefinite"
        case .until(let d): return "until:\(d.timeIntervalSince1970)"
        case .none, .once: return nil
        }
    }

    /// 保存した文字から戻す。時間の過ぎたものや読めないものは nil
    public init?(storedValue: String?, now: Date = Date()) {
        guard let v = storedValue else { return nil }
        if v == "indefinite" {
            self = .indefinite
        } else if v.hasPrefix("until:"), let t = TimeInterval(v.dropFirst("until:".count)), Date(timeIntervalSince1970: t) > now {
            self = .until(Date(timeIntervalSince1970: t))
        } else {
            return nil
        }
    }

    /// コピーを 1 回取り込むときに呼ぶ。記録しないなら true を返す。
    /// 「次の 1 回だけ」はここで使い切り、時間の過ぎた一時停止はここで解く。
    public mutating func consumeOnCapture(now: Date = Date()) -> Bool {
        if isActive(at: now) {
            if self == .once { self = .none }
            return true
        }
        if case .until = self { self = .none }
        return false
    }
}
