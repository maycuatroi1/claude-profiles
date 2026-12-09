import AppKit
import Carbon
import SwiftUI

struct WaitingRow: Identifiable, Equatable {
    let profile: Profile
    let session: RunningSession
    let status: SessionStatus

    var id: String { "\(profile.id)/\(session.id)" }

    static func rows(
        profiles: [Profile], sessions: [String: [RunningSession]], statuses: [String: SessionStatus], query: String
    ) -> [WaitingRow] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let all = profiles.flatMap { profile in
            (sessions[profile.id] ?? []).map { session in
                WaitingRow(
                    profile: profile, session: session, status: statuses["\(profile.id)/\(session.id)"] ?? .idle)
            }
        }
        return all.filter { row in
            needle.isEmpty
                || [row.session.title, row.session.cwd ?? "", row.profile.name].contains {
                    $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
        }
        .sorted {
            $0.status != $1.status
                ? $0.status < $1.status
                : ($0.session.lastActivity ?? .distantPast) > ($1.session.lastActivity ?? .distantPast)
        }
    }
}

@MainActor
final class WaitingState: ObservableObject {
    @Published var query = ""
    @Published var selection = 0
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class WaitingPanel {
    private var panel: KeyPanel?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private let state = WaitingState()
    private weak var model: AppModel?

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(_ model: AppModel) {
        isVisible ? close() : show(model)
    }

    func show(_ model: AppModel) {
        self.model = model
        state.query = ""
        state.selection = 0
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let host = NSHostingView(
            rootView: WaitingView(onOpen: { [weak self] row in self?.open(row) }).environmentObject(model)
                .environmentObject(state))
        host.sizingOptions = []
        panel.contentView = host
        let size = WaitingView.panelSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrame(
                NSRect(
                    x: (visible.midX - size.width / 2).rounded(),
                    y: (visible.maxY - visible.height * 0.18 - size.height + WaitingView.margin).rounded(),
                    width: size.width, height: size.height), display: true)
        }
        panel.makeKeyAndOrderFront(nil)
        installMonitor()
    }

    func close() {
        panel?.orderOut(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func open(_ row: WaitingRow) {
        close()
        model?.openWaiting(row)
    }

    private func rows() -> [WaitingRow] {
        guard let model else { return [] }
        return WaitingRow.rows(
            profiles: model.profiles, sessions: model.sessions, statuses: model.statuses, query: state.query)
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            let count = self.rows().count
            switch Int(event.keyCode) {
            case kVK_DownArrow:
                if count > 0 { self.state.selection = min(self.state.selection + 1, count - 1) }
            case kVK_UpArrow:
                self.state.selection = max(self.state.selection - 1, 0)
            case kVK_Return, kVK_ANSI_KeypadEnter:
                let rows = self.rows()
                if rows.indices.contains(self.state.selection) { self.open(rows[self.state.selection]) }
            case kVK_Escape:
                self.close()
            default:
                return event
            }
            return nil
        }
    }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
        return panel
    }
}

struct WaitingView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var state: WaitingState
    @FocusState private var searching: Bool
    let onOpen: (WaitingRow) -> Void

    private static let rowHeight: CGFloat = 44
    private static let headerHeight: CGFloat = 26
    private static let maxListHeight: CGFloat = 420

    private var rows: [WaitingRow] {
        WaitingRow.rows(profiles: model.profiles, sessions: model.sessions, statuses: model.statuses, query: state.query)
    }

    var body: some View {
        let rows = self.rows
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(.secondary)
                TextField("Search open sessions", text: $state.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($searching)
                    .onChange(of: state.query) { _ in state.selection = 0 }
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            Divider()
            if rows.isEmpty {
                Text(model.sessions.values.allSatisfy(\.isEmpty) ? "No Code session is open" : "No session matches")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
            } else {
                list(rows)
            }
        }
        .frame(width: Self.width)
        .background(VisualEffect().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
        .padding(Self.margin)
        .frame(height: Self.panelSize.height, alignment: .top)
        .onAppear { searching = true }
    }

    static let width: CGFloat = 620
    static let margin: CGFloat = 36
    // The panel keeps one size while the list grows and shrinks, so the search field never moves.
    static var panelSize: CGSize {
        CGSize(width: width + 2 * margin, height: 51 + maxListHeight + 2 * margin)
    }

    private struct Indexed: Identifiable {
        let index: Int
        let row: WaitingRow
        var id: String { row.id }
    }

    private struct Group: Identifiable {
        let status: SessionStatus
        let items: [Indexed]
        var id: Int { status.rawValue }
    }

    private func list(_ rows: [WaitingRow]) -> some View {
        let indexed = rows.enumerated().map { Indexed(index: $0.offset, row: $0.element) }
        let groups = Dictionary(grouping: indexed) { $0.row.status }
            .map { Group(status: $0.key, items: $0.value) }
            .sorted { $0.status < $1.status }
        let height = CGFloat(groups.count) * Self.headerHeight + CGFloat(rows.count) * Self.rowHeight + 12
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        Text(group.status.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .frame(height: Self.headerHeight, alignment: .bottomLeading)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.items) { item in
                            WaitingRowView(row: item.row, selected: item.index == state.selection)
                                .frame(height: Self.rowHeight)
                                .id(item.index)
                                .contentShape(Rectangle())
                                .onTapGesture { onOpen(item.row) }
                                .onHover { if $0 { state.selection = item.index } }
                        }
                    }
                }
                .padding(6)
            }
            .frame(height: min(height, Self.maxListHeight))
            .onChange(of: state.selection) { proxy.scrollTo($0) }
        }
    }
}

private struct WaitingRowView: View {
    let row: WaitingRow
    let selected: Bool

    private var tint: Color { palette[row.profile.color % palette.count] }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: row.status.symbol)
                .font(.system(size: 15))
                .foregroundStyle(row.status.color)
                .frame(width: 20)
                .accessibilityLabel(row.status.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.session.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if let cwd = row.session.cwd {
                    Text(abbreviateHome(cwd))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(row.profile.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.14)))
            Text(shortAge(row.session.lastActivity))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 30, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.2) : Color.clear))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

extension SessionStatus {
    var title: String {
        switch self {
        case .needsYou: return "Needs you"
        case .done: return "Done"
        case .working: return "Working"
        case .idle: return "Idle"
        }
    }

    var symbol: String {
        switch self {
        case .needsYou: return "questionmark.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .working: return "circle.dotted"
        case .idle: return "circle"
        }
    }

    var color: Color {
        switch self {
        case .needsYou: return .orange
        case .done: return .green
        case .working: return .secondary
        case .idle: return Color.secondary.opacity(0.6)
        }
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
