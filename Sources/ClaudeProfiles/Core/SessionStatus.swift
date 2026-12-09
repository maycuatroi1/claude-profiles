import Foundation

enum SessionStatus: Int, Comparable {
    case needsYou, done, working, idle

    // A finished turn counts as done until the session is shown again after it.
    init(state: SessionWatcher.State, changed: Date, lastFocused: Date?) {
        switch state {
        case .asking: self = .needsYou
        case .working: self = .working
        case .idle: self = changed > (lastFocused ?? .distantPast) ? .done : .idle
        }
    }

    var waitsForYou: Bool { self == .needsYou || self == .done }

    static func < (lhs: SessionStatus, rhs: SessionStatus) -> Bool { lhs.rawValue < rhs.rawValue }
}
