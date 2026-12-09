import AppKit
import SwiftUI

// Every profile is the same Claude app, so its windows carry no account name of their own.
@MainActor
final class WindowTags {
    private var panels: [CGWindowID: (panel: NSPanel, profile: Profile)] = [:]
    private var sizes: [String: CGSize] = [:]
    private var timer: Timer?
    private var lastOrder: [CGWindowID] = []
    private let owners: () -> [pid_t: Profile]

    init(owners: @escaping () -> [pid_t: Profile]) {
        self.owners = owners
    }

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for entry in panels.values { entry.panel.orderOut(nil) }
        panels = [:]
        lastOrder = []
    }

    func update() {
        let owners = self.owners()
        let (windows, depths) = ClaudeWindows.onScreen()
        let order = windows.map(\.id)
        let reorder = order != lastOrder
        lastOrder = order
        let screens = WindowLayout.visibleScreens
        let mainHeight = WindowLayout.mainHeight
        var shown: Set<CGWindowID> = []
        for window in windows {
            guard let profile = owners[window.pid] else { continue }
            shown.insert(window.id)
            let entry = panel(for: window.id, profile: profile)
            let size = size(of: profile)
            let frame = WindowLayout.tagFrame(size: size, window: window.frame, screens: screens)
            let target = WindowLayout.flipped(frame, mainHeight: mainHeight)
            let number = entry.panel.windowNumber
            let behind = (number > 0 ? depths[CGWindowID(number)] : nil).map { $0 > window.depth } ?? true
            if entry.panel.frame != target { entry.panel.setFrame(target, display: true) }
            if reorder || behind { entry.panel.order(.above, relativeTo: Int(window.id)) }
        }
        for (id, entry) in panels where !shown.contains(id) {
            entry.panel.orderOut(nil)
            panels[id] = nil
        }
    }

    private func size(of profile: Profile) -> CGSize {
        let key = "\(profile.name)|\(profile.color)"
        if let size = sizes[key] { return size }
        // Measured off-window: the panel's own hosting view does not size itself.
        let size = NSHostingView(rootView: WindowTag(profile: profile)).fittingSize
        sizes[key] = size
        return size
    }

    private func host(_ profile: Profile) -> NSView {
        let host = NSHostingView(rootView: WindowTag(profile: profile))
        host.sizingOptions = []
        return host
    }

    private func panel(for id: CGWindowID, profile: Profile) -> (panel: NSPanel, profile: Profile) {
        if let entry = panels[id] {
            guard entry.profile != profile else { return entry }
            entry.panel.contentView = host(profile)
            panels[id] = (entry.panel, profile)
            return panels[id]!
        }
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = host(profile)
        panels[id] = (panel, profile)
        return (panel, profile)
    }
}

struct WindowTag: View {
    let profile: Profile

    private var tint: Color { palette[profile.color % palette.count] }

    var body: some View {
        HStack(spacing: 5) {
            Text(initials(profile.name))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 14, height: 14)
                .background(Circle().fill(Color.white))
            Text(profile.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
        }
        .padding(.leading, 3)
        .padding(.trailing, 8)
        .frame(height: WindowLayout.tagHeight)
        .background(Capsule().fill(tint).overlay(Capsule().fill(Color.black.opacity(0.18))))
        .fixedSize()
        .accessibilityHidden(true)
    }
}
