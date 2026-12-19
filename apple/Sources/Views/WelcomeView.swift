// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct WelcomeView: View {
    @Environment(Account.self) private var account
    @FocusState private var editing: Bool
    @State private var about = false
    @State private var changingServer = false
    @ScaledMetric(relativeTo: .title) private var digitSize: CGFloat = 31

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Film.ink.ignoresSafeArea()
                RadialGradient(colors: [Color(red: 99/255, green: 102/255, blue: 241/255).opacity(0.22), .clear],
                               center: .top, startRadius: 0, endRadius: max(415, geo.size.height * 0.69))
                    .ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 27) {
                        Wordmark(size: 31)
                        VStack(alignment: .leading, spacing: 20) {
                            switch account.phase {
                            case .requesting, .saving:
                                Text(account.phase == .requesting ? "Getting your code…" : "Signing you in…")
                                    .font(.title2.bold())
                                    .fixedSize(horizontal: false, vertical: true)
                                ProgressView().controlSize(.large).tint(.white)
                                if account.phase == .requesting { cancel }
                            case .waiting(let code):
                                codeDisplay(code)
                            case .reconnect(let message):
                                Text("Reconnect to your library").font(.title2.bold())
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Button("Try again") { account.restore() }
                                    .buttonStyle(FilmButton(kind: .bright, fullWidth: true, height: 46))
                                Button("Sign out of this device") { Task { await account.signOut() } }
                                    .buttonStyle(FilmButton(kind: .glass, fullWidth: true))
                                if let message = account.message { warning(message) }
                            default:
                                connectionForm
                            }
                        }
                        .padding(23)
                        .frame(maxWidth: 405, alignment: .leading)
                        .background(Color(white: 11/255).opacity(0.83), in: .rect(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.11)))
                        .shadow(color: .black.opacity(0.20), radius: 20, y: 8)
                        Button { about = true } label: {
                            Label("About SamStream", systemImage: "info.circle")
                                .font(.footnote).foregroundStyle(.white.opacity(0.66))
                                .padding(.vertical, 8)
                        }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 30)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .onChange(of: editing) { _, active in
            if active { account.beginServerEdit() }
        }
        .sheet(isPresented: $about) { AboutSheet() }
    }

    private var connectionForm: some View {
        @Bindable var state = account
        return VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sign in").font(.title2.bold()).tracking(-0.55)
                Text(account.supportsCloud
                     ? "Use your saved iCloud sign-in or approve a code on a device already connected to your server."
                     : "Approve a code on a device already connected to your server.")
                    .font(.callout).lineSpacing(2).foregroundStyle(Film.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Server").font(.subheadline.weight(.semibold))
                    Spacer()
                    if changingServer || account.serverText != ServerAddress.community {
                        Button("Use community server") {
                            account.serverText = ServerAddress.community
                            changingServer = false
                            editing = false
                            account.message = nil
                        }.buttonStyle(.plain).font(.footnote.weight(.medium)).foregroundStyle(Film.highlight)
                    }
                }
                if !changingServer && account.serverText == ServerAddress.community {
                    Button {
                        changingServer = true
                        editing = true
                    } label: {
                        HStack(spacing: 13) {
                            Image(systemName: "server.rack").font(.title3).foregroundStyle(Film.highlight)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Midnight Ignite").font(.body.weight(.medium))
                                Text("AIOStreams · Stable").foregroundStyle(Film.secondary).font(.caption)
                            }
                            Spacer()
                            Image(systemName: "pencil").font(.subheadline).foregroundStyle(Film.secondary)
                        }
                        .padding(13).contentShape(.rect)
                        .background(.white.opacity(0.05), in: .rect(cornerRadius: 11))
                        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Film.divider))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit server, Midnight Ignite, AIOStreams stable")
                    .accessibilityIdentifier("auth.editServer")
                    .help("Edit server address")
                } else {
                HStack(spacing: 12) {
                    Image(systemName: "server.rack").foregroundStyle(Film.secondary)
                    TextField("https://example.org/jellyfin", text: $state.serverText, axis: .vertical)
                        .lineLimit(1...3).textFieldStyle(.plain)
                        .font(.system(.callout, design: .default))
                        .autocorrectionDisabled()
                        .focused($editing)
                        .accessibilityLabel("Server address")
                        .accessibilityIdentifier("auth.server")
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    if editing {
                        Button { account.serverText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("Clear address")
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 14)
                .background(Film.panel.opacity(0.92), in: .rect(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(editing ? Film.accent : .white.opacity(0.19)))
                }
            }
            if let message = account.message { warning(message) }
            VStack(spacing: 12) {
                Button {
                    editing = false
                    account.connect()
                } label: {
                    Label("Quick Connect", systemImage: "rectangle.connected.to.line.below")
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("auth.connect")
                .buttonStyle(FilmButton(kind: .bright, fullWidth: true, height: 46))
                .disabled(account.serverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
                if account.supportsCloud {
                    Button {
                        editing = false
                        account.useCloud()
                    } label: {
                        Label("Use iCloud sign-in", systemImage: "icloud")
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("auth.iCloud")
                    .accessibilityHint("Connect to the server saved in your iCloud Keychain.")
                    .buttonStyle(FilmButton(kind: .glass, fullWidth: true, height: 46))
                }
                Button { editing = false; account.useDemo() } label: {
                    Label("Explore the demo", systemImage: "play.circle")
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("auth.demo")
                .buttonStyle(FilmButton(kind: .dark, fullWidth: true, height: 44))
                Text("Sample films · No account needed")
                    .font(.footnote).foregroundStyle(Film.secondary)
            }
        }
    }

    @ViewBuilder private func codeDisplay(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quick Connect").font(.title2.bold()).tracking(-0.55)
                .accessibilityAddTraits(.isHeader)
            Text("Keep this screen open. Approve the code on a device signed in to the same server.")
                .font(.callout).foregroundStyle(Film.secondary).lineSpacing(2)
        }
        .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 12) {
            digitGroup(code.prefix(3))
            digitGroup(code.suffix(3))
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(code.map(String.init).joined(separator: " "))
        .accessibilityIdentifier("auth.code")
        .privacySensitive()
        VStack(alignment: .leading, spacing: 14) {
            directions("SamStream", icon: "person.crop.circle", path: "You → Quick Connect")
            directions("AIOStreams on the web", icon: "globe", path: "Settings → Account → Quick Connect")
        }
        HStack(spacing: 12) {
            ProgressView().controlSize(.small).tint(.white)
            Text(account.message ?? "Waiting for approval…").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        cancel
    }

    private func digitGroup(_ digits: Substring) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(digits.enumerated()), id: \.offset) { _, digit in
                Text(String(digit))
                    .font(.system(size: min(45, max(27, digitSize)), weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: min(80, max(55, digitSize * 2)))
                    .background(.white.opacity(0.1), in: .rect(cornerRadius: 12))
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
    }

    private func directions(_ title: LocalizedStringKey, icon: String, path: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(Film.accent).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(path).font(.callout).foregroundStyle(Film.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var cancel: some View {
        Button("Cancel") { account.cancel() }
            .buttonStyle(FilmButton(kind: .glass, fullWidth: true)).keyboardShortcut(.cancelAction)
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.circle")
            .foregroundStyle(Film.highlight).font(.callout).fixedSize(horizontal: false, vertical: true)
    }
}
