import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            VStack(spacing: 2) {
                ForEach(Array(model.profiles.enumerated()), id: \.element.id) { index, profile in
                    ProfileRow(profile: profile, index: index)
                }
            }
            .padding(6)
            if adding {
                Divider()
                AddProfileForm(onClose: { adding = false })
            } else {
                Button {
                    adding = true
                } label: {
                    Label("Add profile", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(RowButtonStyle())
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
            if let message = model.message {
                MessageBanner(text: message) { model.message = nil }
            }
            Divider()
            SessionsSection()
            Divider()
            SyncSection()
            Divider()
            footer
        }
        .frame(width: 360)
        .onAppear { model.refresh() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.2.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(palette[0])
            VStack(alignment: .leading, spacing: 1) {
                Text("Claude Profiles").font(.system(size: 13, weight: .semibold))
                Text("One Claude account per profile").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.toggleWaiting()
            } label: {
                Image(systemName: "list.bullet.rectangle")
            }
            .buttonStyle(.borderless)
            .help("Open sessions (⌃⌥`)")
            .accessibilityLabel("Open sessions")
            Button {
                model.arrange()
            } label: {
                Image(systemName: "rectangle.split.3x1")
            }
            .buttonStyle(.borderless)
            .help("Arrange windows")
            .accessibilityLabel("Arrange windows")
            .disabled(model.running.isEmpty)
            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh")
            .accessibilityLabel("Refresh")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Other profiles when switching")
                Spacer()
                Picker("Other profiles when switching", selection: $model.othersOnSwitch) {
                    Text("Leave open").tag(OthersOnSwitch.keep)
                    Text("Hide").tag(OthersOnSwitch.hide)
                    Text("Quit").tag(OthersOnSwitch.quit)
                }
                .labelsHidden()
                .fixedSize()
            }
            if model.othersOnSwitch == .hide {
                Text(
                    model.canMoveWindows
                        ? "One window: the others keep running hidden, and the profile you switch to takes the same place."
                        : "The others keep running hidden. To open each profile in the same place, allow Claude Profiles under Accessibility."
                )
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                if !model.canMoveWindows {
                    Button("Allow Window Moving…") { WindowFrames.askForAccess() }.controlSize(.small)
                }
            }
            Toggle("Notify when a session finishes, naming its profile", isOn: $model.notifySessions)
            if model.notifySessions {
                HStack(alignment: .firstTextBaseline) {
                    Text(
                        model.notificationsAllowed
                            ? "Turn off Claude's own notifications so each one arrives once."
                            : "macOS has notifications turned off for Claude Profiles."
                    )
                    .font(.system(size: 10.5))
                    .foregroundStyle(model.notificationsAllowed ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(model.notificationsAllowed ? "Claude's…" : "Turn On…") {
                        Notifier.openSettings(
                            for: model.notificationsAllowed ? claudeBundleID : Bundle.main.bundleIdentifier ?? "")
                    }
                    .controlSize(.small)
                }
            }
            Toggle("Profile name on each window", isOn: $model.windowTagsOn)
            Toggle("⌃⌥` shows open sessions", isOn: $model.waitingHotKey)
            Toggle("⌃⌥⇥ rotates through profiles", isOn: $model.cycleHotKey)
            Toggle("Open at login", isOn: $model.launchAtLogin)
            HStack {
                Text("⌘1 to ⌘9 switch profiles").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .toggleStyle(.checkbox)
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
