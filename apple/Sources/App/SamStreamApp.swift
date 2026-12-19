// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

@main
struct SamStreamApp: App {
    @State private var account = Account(cloud: CloudSignInVault.supported ? CloudSignInVault() : nil)
    var body: some Scene {
        #if os(macOS)
        Window("SamStream", id: "library") {
            RootView()
                .environment(account)
                .frame(minWidth: 760, minHeight: 555)
        }
        .defaultSize(width: 1270, height: 832)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button("Account & Server…") { NotificationCenter.default.post(name: .showAccount, object: nil) }
                    .keyboardShortcut(",", modifiers: [.command]).disabled(account.phase != .ready)
            }
            CommandMenu("Library") {
                ForEach(Array(SectionID.allCases.enumerated()), id: \.element) { index, section in
                    Button(section.rawValue) {
                        NotificationCenter.default.post(name: .showSection, object: section.rawValue)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(account.phase != .ready)
                }
                Divider()
                Button("Find a Title…") {
                    NotificationCenter.default.post(name: .showSection, object: SectionID.search.rawValue)
                }.keyboardShortcut("f", modifiers: .command).disabled(account.phase != .ready)
                Button("Switch Profiles…") {
                    NotificationCenter.default.post(name: .switchProfiles, object: nil)
                }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(account.phase != .ready)
                Button("Refresh Library") { NotificationCenter.default.post(name: .reloadLibrary, object: nil) }
                    .keyboardShortcut("r", modifiers: .command).disabled(account.phase != .ready)
            }
        }
        #else
        WindowGroup { RootView().environment(account) }
        #endif
    }
}

extension Notification.Name {
    static let switchProfiles = Notification.Name("SamStream.switchProfiles")
    static let showAccount = Notification.Name("SamStream.showAccount")
    static let showSection = Notification.Name("SamStream.showSection")
    static let reloadLibrary = Notification.Name("SamStream.reloadLibrary")
}

struct RootView: View {
    @Environment(Account.self) private var account
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ZStack {
            Film.ink.ignoresSafeArea()
            if account.phase == .ready {
                ProfileLibrary(session: account.session, justConnected: account.justConnected).id(account.changeID)
            } else if account.phase == .restoring {
                VStack(spacing: 24) {
                    Wordmark(size: 30)
                    ProgressView().tint(.white)
                    Button("Cancel") { account.cancel() }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            } else {
                WelcomeView()
            }
        }
        .preferredColorScheme(.dark)
        .tint(Film.accent)
        .foregroundStyle(.white)
        .task { account.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { account.resumeIfNeeded() }
        }
    }
}

private struct ProfileLibrary: View {
    @Environment(Account.self) private var account
    @State private var viewers: ViewerProfiles

    init(session: ServerSession?, justConnected: Bool) {
        _viewers = State(initialValue: ViewerProfiles(session: session, justConnected: justConnected))
    }

    var body: some View {
        Group {
            if let service = viewers.service, let viewer = viewers.active {
                LibraryShell(service: service, isDemo: viewers.isDemo)
                    .id(viewer.id)
            } else if let problem = viewers.problem {
                VStack(spacing: 12) {
                    Wordmark()
                    Notice(message: problem) { viewers.open() }
                    Button("Sign out") { Task { await account.signOut() } }
                        .buttonStyle(FilmButton(kind: .dark))
                }.padding()
            } else if viewers.profiles.isEmpty {
                ProgressView().tint(.white)
            } else {
                ProfilePicker()
            }
        }
        .environment(viewers)
        .task { viewers.open() }
    }
}
