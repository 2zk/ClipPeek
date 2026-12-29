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

    /// コピーの取り込みを始めるときに呼ぶ。取り込まずに止めるなら true を返す。時間の過ぎた一時停止は、ここで解く。
    /// 「次の 1 回だけ」はここでは止めず、実際に記録するところで使い切る（useOnce）。
    /// 機密に指定されているなどで、もともと記録しないコピーで使い切ると、利用者が記録したくなかった次のコピーが記録されてしまうため
    public mutating func stopsCapture(now: Date = Date()) -> Bool {
        switch self {
        case .none, .once: return false
        case .indefinite: return true
        case .until(let end):
            if end > now { return true }
            self = .none
            return false
        }
    }

    /// 「次の 1 回だけ」を、記録するはずだったコピーで使い切る。使い切って記録しないなら true を返す
    public mutating func useOnce() -> Bool {
        guard self == .once else { return false }
        self = .none
        return true
    }
}
