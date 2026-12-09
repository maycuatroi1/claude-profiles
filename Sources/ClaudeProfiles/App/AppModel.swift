import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var settings: ProfileSettings
    @Published var running: [String: NSRunningApplication] = [:]
    @Published var frontPID: pid_t = 0
    @Published var accounts: [String: AccountInfo] = [:]
    @Published var sessionCounts: [String: Int] = [:]
    /// Code sessions open right now, by profile id.
    @Published var sessions: [String: [RunningSession]] = [:]
    /// The Claude instance that was frontmost last; 0 when none runs.
    @Published var lastClaudePID: pid_t = 0
    @Published var canMoveWindows = WindowFrames.allowed
    @Published var notificationsAllowed = true
    @Published var busy: Set<String> = []
    @Published var lastSync: (date: Date, report: SyncReport)?
    @Published var syncing = false
    @Published var message: String?
    /// By "<profile id>/<session id>".
    @Published var statuses: [String: SessionStatus] = [:]

    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var hotKey: HotKey?
    private var waitingKey: HotKey?
    private var watchTimer: Timer?
    private let watcher = SessionWatcher()
    private let notifier = Notifier()
    private let waitingPanel = WaitingPanel()
    private lazy var windowTags = WindowTags { [weak self] in self?.runningOwners ?? [:] }
    private var seenAt: [String: Date] = [:]

    /// `live: false` builds a still model for `--snapshot`: no sync, no timers.
    init(live: Bool = true) {
        settings = ProfileStore.load()
        refresh()
        guard live else {
            // A still picture shows what a sync would do now, without doing it.
            lastSync = (
                Date(), SessionSync(dryRun: true, keepDays: settings.keepSessionDays).run(profiles, running: Set(running.keys))
            )
            return
        }
        sync()
        updateHotKey()
        updateWaitingKey()
        listenForCommands()
        // init runs inside SwiftUI's first render; sizing the tags' hosting views there aborts the graph.
        DispatchQueue.main.async { [weak self] in self?.updateWindowTags() }
        notifier.onOpen = { [weak self] profileID, sessionID in
            guard let profile = self?.profiles.first(where: { $0.id == profileID }) else { return }
            self?.open(profile, session: sessionID)
        }
        updateWatching()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
                self?.sync()
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        let names = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
        ]
        for name in names {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    let isClaude = app?.bundleIdentifier == claudeBundleID
                    Task { @MainActor in
                        guard let self else { return }
                        if name == NSWorkspace.didActivateApplicationNotification {
                            self.frontPID = app?.processIdentifier ?? 0
                            if isClaude { self.lastClaudePID = self.frontPID }
                            if self.windowTags.isRunning { self.windowTags.update() }
                        } else if isClaude {
                            self.refresh()
                            // A profile that just quit can now take updated records.
                            if name == NSWorkspace.didTerminateApplicationNotification { self.sync() }
                            if name == NSWorkspace.didLaunchApplicationNotification, let app { self.placeArranged(app) }
                        }
                    }
                })
        }
    }

    var profiles: [Profile] { settings.profiles }

    func refresh() {
        let instances = ClaudeInstances.list()
        var map: [String: NSRunningApplication] = [:]
        for profile in profiles {
            if let app = ClaudeInstances.find(profile, in: instances) { map[profile.id] = app }
            accounts[profile.id] = AccountInfo.read(profile.dataURL)
            sessionCounts[profile.id] = SessionSync.sessionDir(profile).map { SessionSync.sessionFiles($0).count } ?? 0
        }
        running = map
        sessions = RunningSessions.list(profiles, instances: instances)
        let front = NSWorkspace.shared.frontmostApplication
        frontPID = front?.processIdentifier ?? 0
        if front?.bundleIdentifier == claudeBundleID {
            lastClaudePID = frontPID
        } else if !map.values.contains(where: { $0.processIdentifier == lastClaudePID }) {
            lastClaudePID = 0
        }
        canMoveWindows = WindowFrames.allowed
        if watchTimer != nil { notifier.checkPermission { [weak self] in self?.notificationsAllowed = $0 } }
    }

    /// The profile of the Claude used last, which the menu bar icon shows.
    var lastClaudeProfile: Profile? {
        guard lastClaudePID != 0 else { return nil }
        return profiles.first { running[$0.id]?.processIdentifier == lastClaudePID }
    }

    func isFront(_ profile: Profile) -> Bool {
        guard let app = running[profile.id] else { return false }
        return app.processIdentifier == frontPID
    }

    func sync() {
        guard !syncing else { return }
        syncing = true
        let profiles = self.profiles
        let runningIDs = Set(running.keys)
        let keepDays = settings.keepSessionDays
        Task.detached(priority: .utility) {
            let report = autoreleasepool { SessionSync(keepDays: keepDays).run(profiles, running: runningIDs) }
            await MainActor.run {
                self.lastSync = (Date(), report)
                self.syncing = false
                if let problem = report.problems.first { self.message = "Sync problem: \(problem)" }
                self.refresh()
            }
        }
    }

    /// Every few seconds: which sessions are open, and which of them just
    /// finished or asked something.
    private func watchSessions() {
        autoreleasepool { pollSessions() }
    }

    private func pollSessions() {
        let instances = ClaudeInstances.list()
        let open = RunningSessions.list(profiles, instances: instances)
        if open != sessions { sessions = open }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let events = watcher.poll(open)
        var onScreen: String?
        if let profile = profiles.first(where: { ClaudeInstances.find($0, in: instances)?.processIdentifier == front }),
            let shown = open[profile.id]?.max(by: { ($0.lastFocused ?? .distantPast) < ($1.lastFocused ?? .distantPast) })
        {
            onScreen = shown.id
            seenAt["\(profile.id)/\(shown.id)"] = Date()
        }
        updateStatuses(open)
        guard notifySessions else { return }
        for event in events {
            guard let profile = profiles.first(where: { $0.id == event.session.profileID }) else { continue }
            // The session on screen in the Claude in front needs no notification.
            if ClaudeInstances.find(profile, in: instances)?.processIdentifier == front, onScreen == event.session.id {
                continue
            }
            notifier.post(event, profile: profile)
        }
    }

    func primeStatuses() {
        _ = watcher.poll(sessions)
        updateStatuses(sessions)
    }

    private func updateStatuses(_ open: [String: [RunningSession]]) {
        var next: [String: SessionStatus] = [:]
        for (profileID, list) in open {
            for session in list {
                let key = "\(profileID)/\(session.id)"
                guard let change = watcher.change(of: session) else { continue }
                let looked = [session.lastFocused, seenAt[key]].compactMap { $0 }.max()
                next[key] = SessionStatus(state: change.state, changed: change.changed, lastFocused: looked)
            }
        }
        seenAt = seenAt.filter { next[$0.key] != nil }
        if next != statuses { statuses = next }
    }

    private func updateWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
        guard notifySessions || waitingHotKey else {
            statuses = [:]
            return
        }
        if notifySessions {
            notifier.start()
            notifier.checkPermission { [weak self] in self?.notificationsAllowed = $0 }
        }
        watchSessions()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.watchSessions() }
        }
    }

    /// Switches to the profile; with `session`, also opens that Code session in it.
    func openWaiting(_ row: WaitingRow) {
        seenAt[row.id] = Date()
        if let status = statuses[row.id], status == .done { statuses[row.id] = .idle }
        open(row.profile, session: row.session.id)
    }

    func toggleWaiting() {
        refresh()
        waitingPanel.toggle(self)
    }

    var waitingCount: Int { statuses.values.filter(\.waitsForYou).count }

    private var runningOwners: [pid_t: Profile] {
        var owners: [pid_t: Profile] = [:]
        for profile in profiles {
            if let app = running[profile.id] { owners[app.processIdentifier] = profile }
        }
        return owners
    }

    func arrange() {
        guard WindowFrames.allowed else {
            WindowFrames.askForAccess()
            message = "Allow Claude Profiles under Accessibility, then arrange again."
            return
        }
        refresh()
        let live = profiles.compactMap { profile in running[profile.id].map { (profile, $0) } }
        guard !live.isEmpty else {
            message = "No profile is running."
            return
        }
        let margin = windowTagsOn ? WindowLayout.tagHeight + 4 : 0
        let slots = WindowLayout.slots(count: live.count, screens: WindowLayout.visibleScreens, topMargin: margin)
        var frames = settings.arrangedFrames ?? [:]
        for ((profile, app), slot) in zip(live, slots) {
            app.unhide()
            if WindowFrames.setFrame(slot, of: app) { frames[profile.id] = ArrangedFrame(slot) }
        }
        settings.arrangedFrames = frames
        persist()
        if windowTags.isRunning { windowTags.update() }
    }

    private func placeArranged(_ app: NSRunningApplication) {
        guard settings.others != .hide, WindowFrames.allowed,
            let profile = profiles.first(where: { running[$0.id]?.processIdentifier == app.processIdentifier }),
            let frame = settings.arrangedFrames?[profile.id]
        else { return }
        Task { await WindowFrames.place(app, at: frame.rect) }
    }

    private func listenForCommands() {
        let center = DistributedNotificationCenter.default()
        let commands: [(String, () -> Void)] = [
            (Commands.arrange, { [weak self] in self?.arrange() }),
            (Commands.waiting, { [weak self] in self?.toggleWaiting() }),
        ]
        for (name, action) in commands {
            observers.append(
                center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                    Task { @MainActor in action() }
                })
        }
    }

    func open(_ profile: Profile, session: String? = nil) {
        guard !busy.contains(profile.id) else { return }
        busy.insert(profile.id)
        let settings = self.settings
        let previous = running.values.first { $0.processIdentifier == lastClaudePID }
        Task {
            do {
                try await Launcher.switchTo(profile, settings: settings, from: previous)
                if let session, let app = ClaudeInstances.find(profile) { Launcher.showSession(session, in: app) }
            } catch {
                message = error.localizedDescription
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            busy.remove(profile.id)
            refresh()
        }
    }

    /// ⌃⌥⇥: the next profile, with its name shown in the middle of the screen.
    func cycle() {
        let current = lastClaudeProfile?.id
        guard let next = ProfileCycle.next(profiles, running: Set(running.keys), current: current) else { return }
        SwitchHUD.show(next, detail: running[next.id] == nil ? "Starting…" : nil)
        open(next)
        // Count a quick second press from the new profile, before macOS
        // reports it frontmost.
        if let app = running[next.id] { lastClaudePID = app.processIdentifier }
    }

    func quit(_ profile: Profile) {
        guard let app = running[profile.id] else { return }
        busy.insert(profile.id)
        Task {
            if !(await Launcher.terminate(app)) { message = "\(profile.name) did not quit. Quit it from its Claude window." }
            busy.remove(profile.id)
            refresh()
        }
    }

    func restart(_ profile: Profile) {
        guard let app = running[profile.id] else { return open(profile) }
        busy.insert(profile.id)
        let settings = self.settings
        Task {
            if await Launcher.terminate(app) {
                do { try await Launcher.switchTo(profile, settings: settings) } catch { message = error.localizedDescription }
            } else {
                message = "\(profile.name) did not quit, so it was not restarted."
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            busy.remove(profile.id)
            refresh()
        }
    }

    func addProfile(name: String, share: Bool, existingFolder: URL? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmed.isEmpty ? "Profile \(profiles.count + 1)" : trimmed
        let id = ProfileStore.uniqueID(ProfileStore.slug(display), taken: profiles.map(\.id))
        let folder = existingFolder ?? Paths.newProfilesDir.appendingPathComponent(id, isDirectory: true)
        if profiles.contains(where: { canonicalPath($0.dataURL.path) == canonicalPath(folder.path) }) {
            message = "That folder already belongs to another profile."
            return
        }
        let profile = Profile(
            id: id, name: display, dataDir: abbreviateHome(folder.path), color: profiles.count % palette.count,
            shareSessions: share)
        settings.profiles.append(profile)
        persist()
        refresh()
        open(profile)
    }

    func pickExistingFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose an existing Claude data folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = Paths.home
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = ProfileStore.prettyName(url.lastPathComponent, fallback: "Profile \(profiles.count + 1)")
        addProfile(name: name, share: true, existingFolder: url)
    }

    func update(_ profile: Profile, _ change: (inout Profile) -> Void) {
        guard let index = settings.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        change(&settings.profiles[index])
        persist()
        refresh()
    }

    func remove(_ profile: Profile) {
        guard !profile.isDefault else { return }
        settings.profiles.removeAll { $0.id == profile.id }
        persist()
        refresh()
    }

    func move(_ profile: Profile, by offset: Int) {
        guard let index = settings.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        let target = index + offset
        guard settings.profiles.indices.contains(target) else { return }
        settings.profiles.swapAt(index, target)
        persist()
    }

    func reveal(_ profile: Profile) {
        NSWorkspace.shared.activateFileViewerSelecting([profile.dataURL])
    }

    var othersOnSwitch: OthersOnSwitch {
        get { settings.others }
        set {
            settings.othersOnSwitch = newValue
            settings.closeOthersOnSwitch = newValue == .quit
            persist()
            if newValue == .hide && !WindowFrames.allowed { WindowFrames.askForAccess() }
        }
    }

    var notifySessions: Bool {
        get { settings.notifySessions ?? true }
        set {
            settings.notifySessions = newValue
            persist()
            updateWatching()
        }
    }

    var waitingHotKey: Bool {
        get { settings.waitingHotKey ?? true }
        set {
            settings.waitingHotKey = newValue
            persist()
            updateWaitingKey()
            updateWatching()
        }
    }

    var windowTagsOn: Bool {
        get { settings.windowTags ?? true }
        set {
            settings.windowTags = newValue
            persist()
            updateWindowTags()
        }
    }

    var keepSessionDays: Int {
        get { settings.keepSessionDays ?? 0 }
        set {
            settings.keepSessionDays = newValue > 0 ? newValue : nil
            persist()
            sync()
        }
    }

    private func updateWaitingKey() {
        guard waitingHotKey else {
            waitingKey = nil
            return
        }
        guard waitingKey == nil else { return }
        waitingKey = HotKey.waitingSessions { [weak self] in
            Task { @MainActor in self?.toggleWaiting() }
        }
        if waitingKey == nil { message = "Another app already uses ⌃⌥`, so it cannot show open sessions." }
    }

    private func updateWindowTags() {
        windowTagsOn ? windowTags.start() : windowTags.stop()
    }

    var cycleHotKey: Bool {
        get { settings.cycleHotKey ?? true }
        set {
            settings.cycleHotKey = newValue
            persist()
            updateHotKey()
        }
    }

    private func updateHotKey() {
        guard cycleHotKey else {
            hotKey = nil
            return
        }
        guard hotKey == nil else { return }
        hotKey = HotKey.cycleProfiles { [weak self] in
            Task { @MainActor in self?.cycle() }
        }
        if hotKey == nil { message = "Another app already uses ⌃⌥⇥, so it cannot rotate profiles." }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                message = "Could not change the login item: \(error.localizedDescription)"
            }
            objectWillChange.send()
        }
    }

    private func persist() {
        do { try ProfileStore.save(settings) } catch { message = "Could not save settings: \(error.localizedDescription)" }
    }
}
