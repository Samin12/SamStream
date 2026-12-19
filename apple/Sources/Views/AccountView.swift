// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct AccountSheet: View {
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @Environment(ViewerProfiles.self) private var viewers
    let showProfiles: () -> Void
    @State private var preferenceProblem: String?
    @State private var approvalCode = ""
    @State private var saving = false
    @State private var confirmation = false
    @State private var signingOut = false
    @State private var approved = false
    @State private var problem: String?
    @State private var about = false
    @State private var confirmingCloud = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 27) {
                    profileHeader
                    Divider()
                    playbackSettings
                    Divider()
                    if primary && !account.isDemo {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: account.session?.name ?? "Server").font(.headline).privacySensitive()
                            Text(verbatim: account.session?.server.absoluteString ?? "")
                                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true).privacySensitive()
                        }
                        if account.supportsCloud {
                            automaticSignIn.task { await account.checkCloud() }
                        }
                        VStack(alignment: .leading, spacing: 13) {
                            Text("Quick Connect").font(.title3.bold())
                            Text("Sign in another device using the six-digit code on its screen. Only approve a device you recognize.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            TextField("000 000", text: $approvalCode)
                                .textFieldStyle(.plain)
                                .font(.system(size: 27, weight: .semibold, design: .monospaced))
                                .multilineTextAlignment(.center)
                                .padding(14)
                                .background(Film.panel, in: .rect(cornerRadius: 13))
                                .onChange(of: approvalCode) { _, new in
                                    approvalCode = String(new.filter { $0.isASCII && $0.isNumber }.prefix(6))
                                    if !new.isEmpty { approved = false; problem = nil }
                                }
                                .privacySensitive()
                                .environment(\.layoutDirection, .leftToRight)
                                .accessibilityLabel("Device code")
                                .accessibilityIdentifier("account.code")
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                            Button { confirmation = true } label: {
                                Label(saving ? "Approving…" : "Approve device", systemImage: "checkmark.shield")
                                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                            }
                            .buttonStyle(FilmButton(kind: .primary, fullWidth: true))
                            .disabled(approvalCode.count != 6 || saving || account.changingCloud)
                            .confirmationDialog("Sign in the device showing \(approvalCode)?",
                                                isPresented: $confirmation, titleVisibility: .visible) {
                                Button("Approve device") { authorize() }
                                Button("Cancel", role: .cancel) {}
                            }
                            if approved {
                                Label("Device approved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                            if let problem { Text(problem).foregroundStyle(Film.highlight) }
                        }
                        Divider()
                    } else if account.isDemo {
                        Text("Demo profiles, favorites and progress reset when you leave the demo.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Button { about = true } label: {
                        HStack {
                            Label("About SamStream", systemImage: "info.circle")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption)
                        }
                    }.buttonStyle(.plain)
                    if primary || account.isDemo {
                        Button(account.isDemo ? "Exit demo" : "Sign out or change server") {
                            if account.isDemo { signOut() } else { signingOut = true }
                        }
                        .buttonStyle(FilmButton(kind: .dark, fullWidth: true))
                        .accessibilityIdentifier("account.signOut")
                        .disabled(saving || account.changingCloud)
                        .confirmationDialog("Sign out on this device?", isPresented: $signingOut, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive) { signOut() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Your other devices will stay signed in. You can enter a different server after signing out.")
                        }
                        if let message = account.message { Text(message).foregroundStyle(Film.highlight) }
                    }
                }
                .frame(maxWidth: 510, alignment: .leading).padding(24).frame(maxWidth: .infinity)
            }
            .background(Film.ink)
            .navigationTitle(primary ? "Profiles & Account" : "Profile & Playback")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .sheet(isPresented: $about) { AboutSheet() }
        .preferredColorScheme(.dark).tint(Film.accent)
        #if os(macOS)
        .frame(width: 510, height: account.isDemo ? 567 : 665)
        #endif
    }

    private var primary: Bool { viewers.active?.isPrimary == true }

    private var profileHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let viewer = viewers.active {
                HStack(spacing: 15) {
                    ProfileAvatar(avatar: viewer.avatar, size: 56).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: viewer.name).font(.title2.bold()).privacySensitive()
                            .fixedSize(horizontal: false, vertical: true)
                        Text(account.isDemo ? "Demo library" : (primary ? "Server profile" : "On this device"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            Button {
                showProfiles()
                dismiss()
            } label: {
                Label("Switch profiles", systemImage: "person.2.fill")
            }
            .buttonStyle(FilmButton(kind: .dark, fullWidth: true))
            .accessibilityIdentifier("profiles.open")
            .disabled(saving || account.changingCloud)
            Text(primary
                 ? "Add a profile for someone else to keep their favorites, progress and versions separate on this device."
                 : "Your favorites, progress and versions stay on this device. Anyone using this app can switch profiles.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func setting<T>(_ path: WritableKeyPath<ViewerPlayback, T>) -> Binding<T> {
        Binding {
            (viewers.active?.playback ?? ViewerPlayback())[keyPath: path]
        } set: { newValue in
            guard var settings = viewers.active?.playback else { return }
            settings[keyPath: path] = newValue
            do {
                try viewers.updatePlayback(settings)
                preferenceProblem = nil
            } catch { preferenceProblem = displayMessage(error) }
        }
    }

    private func languagePicker(_ label: String, _ key: WritableKeyPath<ViewerPlayback, String>) -> some View {
        Picker(label, selection: setting(key)) {
            ForEach(CaptionChoice.languages, id: \.self) { code in
                Text(Locale.current.localizedString(forLanguageCode: code) ?? code).tag(code)
            }
        }.pickerStyle(.menu)
    }

    private var playbackSettings: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Playback").font(.title3.bold())
            languagePicker("Audio language", \.audioLanguage)
            languagePicker("Subtitle language", \.captionLanguage)
            Toggle("Autoplay next episode", isOn: setting(\.autoplay)).toggleStyle(.switch)
            Text("SamStream looks for both languages on every play. You can switch tracks during a video without changing these preferences.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let preferenceProblem { Text(preferenceProblem).foregroundStyle(Film.highlight) }
        }
    }

    private var automaticSignIn: some View {
        let enabled = account.cloudStatus == .on
        let canChange = account.cloudStatus == .off || enabled
        let busy = account.changingCloud || account.cloudStatus == .checking
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Label("Automatic sign-in", systemImage: "icloud")
                    .font(.headline).foregroundStyle(Film.highlight)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(canChange && !busy)
                Spacer(minLength: 0)
                if busy {
                    ProgressView().controlSize(.small).tint(Film.highlight)
                        .accessibilityLabel(account.changingCloud ? "Saving sign-in settings" : "Checking iCloud Keychain")
                } else if canChange {
                    Toggle("Automatic sign-in", isOn: Binding(
                        get: { enabled },
                        set: { value in if value != enabled { confirmingCloud = true } }
                    ))
                    .toggleStyle(.switch).labelsHidden().tint(Film.brand)
                    .accessibilityLabel("Automatic sign-in")
                    .accessibilityIdentifier("account.autoSignIn")
                    .disabled(saving)
                    .confirmationDialog(enabled ? "Turn off automatic sign-in?" : "Turn on automatic sign-in?",
                                        isPresented: $confirmingCloud, titleVisibility: .visible) {
                        if enabled {
                            Button("Turn off", role: .destructive) {
                                Task { await account.setCloudEnabled(false) }
                            }
                        } else {
                            Button("Turn on") { Task { await account.setCloudEnabled(true) } }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        if enabled {
                            Text("Remove the saved SamStream sign-in from iCloud Keychain. Devices already signed in will stay connected.")
                        } else {
                            Text("Save a SamStream sign-in in iCloud Keychain. Other devices on your Apple Account with Passwords & Keychain enabled can sign in to this server automatically.")
                        }
                    }
                }
            }
            Group {
                switch account.cloudStatus {
                case .checking:
                    Text("Checking iCloud Keychain…")
                case .off:
                    Text("Connect your other devices without a code. Use the same Apple Account with iCloud Passwords & Keychain enabled.")
                case .on:
                    Text("New devices sign in automatically when they use your Apple Account with iCloud Passwords & Keychain enabled.")
                case .otherAccount:
                    Text("The saved iCloud sign-in doesn’t match this profile. Use Quick Connect to add a device.")
                case .unavailable:
                    Text("iCloud Keychain is unavailable. Check your iCloud settings or use Quick Connect below.")
                }
            }
            .font(.callout).foregroundStyle(Film.foreground).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            if let feedback = account.cloudMessage {
                Text(feedback).font(.callout).foregroundStyle(Film.highlight)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if account.cloudStatus == .unavailable {
                Button("Check again", systemImage: "arrow.clockwise") {
                    Task { await account.checkCloud() }
                }
                .buttonStyle(.plain).foregroundStyle(Film.highlight).font(.callout.weight(.semibold))
                .disabled(busy || saving)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Film.accent.opacity(0.08), in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Film.accent.opacity(0.18)))
    }

    private func signOut() {
        Task { await account.signOut() }
    }

    private func authorize() {
        let code = approvalCode
        saving = true
        problem = nil
        Task {
            defer { saving = false }
            do {
                try await account.authorize(code)
                approvalCode = ""
                approved = true
            } catch { problem = displayMessage(error) }
        }
    }
}

struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 21) {
                    Wordmark(size: 27)
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"))")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("A native client for AIOStreams by Viren070 and contributors. SamStream is an independent fork, licensed under the GNU Affero General Public License v3.")
                        .fixedSize(horizontal: false, vertical: true)
                    Link("SamStream source code", destination: URL(string: "https://github.com/Samin12/SamStream")!)
                    Link("Original AIOStreams project", destination: URL(string: "https://github.com/Viren070/AIOStreams")!)
                    Divider()
                    Text("Privacy").font(.title3.bold())
                    Text("SamStream keeps each device’s session in Keychain. If you turn on automatic sign-in, iCloud Keychain also stores a sign-in for other devices on your Apple Account. All profiles use the same server for searches, artwork and media requests. The main profile syncs favorites and progress with the server. Extra profiles store that activity locally. Profile names and version preferences stay on this device. Switching profiles does not require a password. SamStream includes no advertising or analytics.")
                    DisclosureGroup("Sample media & credits") {
                        document("NOTICE", "md")
                    }
                    DisclosureGroup("GNU AGPL v3") {
                        document("LICENSE", nil)
                    }
                    Divider()
                    Text("Acknowledgments").font(.title3.bold())
                    Text("SamStream includes VideoLAN’s VLCKit 4.0.0-b1 for media playback under the GNU LGPL v2.1 or later.")
                        .fixedSize(horizontal: false, vertical: true)
                    Link("VLCKit source code", destination: URL(string: "https://github.com/videolan/vlckit/tree/4.0.0-b1")!)
                    Link("libVLC source code", destination: URL(string: "https://github.com/videolan/vlc/tree/cecd7211ecbce4b76bfe2668c3789be6413a48dd")!)
                    DisclosureGroup("VLCKit credits & relinking") {
                        document("VLCKit-Notice", "txt")
                    }
                    DisclosureGroup("GNU LGPL v2.1") {
                        document("VLCKit-LGPL-2.1", "txt")
                    }
                }.padding(24).frame(maxWidth: 590, alignment: .leading)
            }.background(Film.ink)
            .navigationTitle("About").inlineTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark).tint(Film.accent)
        #if os(macOS)
        .frame(width: 535, height: 535)
        #endif
    }

    private func document(_ name: String, _ ext: String?) -> some View {
        let url = Bundle.main.url(forResource: name, withExtension: ext)
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return Text(verbatim: text ?? "See the source repository for the complete text.")
            .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            .padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    @ViewBuilder func inlineTitle() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
