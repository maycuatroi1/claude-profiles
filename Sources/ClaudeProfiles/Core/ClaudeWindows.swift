import CoreGraphics
import Foundation

struct OnScreenWindow: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect
    let depth: Int
}

// The window server's list needs no Accessibility or Screen Recording permission for owner and bounds.
enum ClaudeWindows {
    static let minimumSize = CGSize(width: 320, height: 240)

    static func onScreen() -> (windows: [OnScreenWindow], depths: [CGWindowID: Int]) {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return ([], [:]) }
        var depths: [CGWindowID: Int] = [:]
        for (depth, info) in list.enumerated() {
            if let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value { depths[id] = depth }
        }
        return (parse(list), depths)
    }

    static func parse(_ list: [[String: Any]]) -> [OnScreenWindow] {
        list.enumerated().compactMap { depth, info in
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            return OnScreenWindow(id: id, pid: pid, frame: frame, depth: depth)
                .accepted(layer: layer, alpha: alpha)
        }
    }
}

extension OnScreenWindow {
    fileprivate func accepted(layer: Int, alpha: Double) -> OnScreenWindow? {
        guard layer == 0, alpha > 0, frame.width >= ClaudeWindows.minimumSize.width,
            frame.height >= ClaudeWindows.minimumSize.height
        else { return nil }
        return self
    }
}
