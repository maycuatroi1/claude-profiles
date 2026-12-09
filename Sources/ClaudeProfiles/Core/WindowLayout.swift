import AppKit

// Top-left origin, y down: the coordinates the Accessibility and window server APIs take.
enum WindowLayout {
    static let gap: CGFloat = 8
    static let tagHeight: CGFloat = 20

    static func slots(count: Int, screens: [CGRect], topMargin: CGFloat = 0) -> [CGRect] {
        guard count > 0, !screens.isEmpty else { return [] }
        let ordered = screens.sorted { $0.minX != $1.minX ? $0.minX < $1.minX : $0.minY < $1.minY }
        let used = min(count, ordered.count)
        var slots: [CGRect] = []
        for (index, screen) in ordered.prefix(used).enumerated() {
            let share = count / used + (index < count % used ? 1 : 0)
            slots += grid(share, in: screen, topMargin: topMargin)
        }
        return slots
    }

    static func grid(_ count: Int, in screen: CGRect, topMargin: CGFloat) -> [CGRect] {
        let rows = count > 3 ? 2 : 1
        let columns = Int((Double(count) / Double(rows)).rounded(.up))
        let area = CGRect(
            x: screen.minX + gap, y: screen.minY + gap,
            width: screen.width - 2 * gap, height: screen.height - 2 * gap)
        let cellWidth = (area.width - CGFloat(columns - 1) * gap) / CGFloat(columns)
        let cellHeight = (area.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
        return (0..<count).map { index in
            let row = index / columns
            let column = index % columns
            let cell = CGRect(
                x: area.minX + CGFloat(column) * (cellWidth + gap), y: area.minY + CGFloat(row) * (cellHeight + gap),
                width: cellWidth, height: cellHeight)
            return CGRect(
                x: cell.minX.rounded(), y: (cell.minY + topMargin).rounded(), width: cell.width.rounded(),
                height: (cell.height - topMargin).rounded())
        }
    }

    static func flipped(_ rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    @MainActor
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    @MainActor
    static var visibleScreens: [CGRect] {
        let height = mainHeight
        return NSScreen.screens.map { flipped($0.visibleFrame, mainHeight: height) }
    }

    static func tagFrame(size: CGSize, window: CGRect, screens: [CGRect]) -> CGRect {
        let x = (window.midX - size.width / 2).rounded()
        let screen = screens.first { $0.intersects(window) } ?? screens.first ?? window
        let above = window.minY - size.height - 2
        let y = above >= screen.minY ? above : window.minY + 6
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}
