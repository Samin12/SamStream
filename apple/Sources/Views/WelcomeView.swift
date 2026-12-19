// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct WelcomeView: View {
    @Environment(Account.self) private var account
    @FocusState private var editing: Bool
    @State private var about = false
    @State private var changingServer = false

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
                                ProgressView().controlSize(.large).tint(.white)
                                if account.phase == .requesting { cancel }
                            case .waiting(let code):
                                codeDisplay(code)
                            case .reconnect(let message):
                                Text("Reconnect to your library").font(.largeTitle.bold())
                                Text(message).foregroundStyle(.secondary)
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
        .sheet(isPresented: $about) { AboutSheet() }
    }

    private var connectionForm: some View {
        @Bindable var state = account
        return VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sign in").font(.title2.bold()).tracking(-0.55)
                Text("Approve a code from a device that’s already signed in to your server.")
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
                }
                .accessibilityIdentifier("auth.connect")
                .buttonStyle(FilmButton(kind: .bright, fullWidth: true, height: 46))
                .disabled(account.serverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
                Button { editing = false; account.useDemo() } label: {
                    Label("Explore the demo", systemImage: "play.circle")
                }
                .accessibilityIdentifier("auth.demo")
                .buttonStyle(FilmButton(kind: .dark, fullWidth: true, height: 44))
                Text("Sample films · No account needed")
                    .font(.footnote).foregroundStyle(Film.secondary)
            }
        }
    }

    @ViewBuilder private func codeDisplay(_ code: String) -> some View {
        Text("Enter this code on a signed-in device").font(.largeTitle.bold()).tracking(-1.2)
        Text("On the same server, open Settings → Account → Quick Connect. Approve this code there and keep this screen open.")
            .font(.body).foregroundStyle(Film.secondary).lineSpacing(3)
        HStack(spacing: 6) {
            ForEach(Array(code.enumerated()), id: \.offset) { index, digit in
                if index == 3 { Spacer().frame(width: 4) }
                Text(String(digit)).font(.system(size: 31, weight: .semibold, design: .rounded)).monospacedDigit()
                    .frame(maxWidth: .infinity, minHeight: 62)
                    .background(.white.opacity(0.1), in: .rect(cornerRadius: 12))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(code.map(String.init).joined(separator: " "))
        .privacySensitive()
        HStack(spacing: 12) {
            ProgressView().controlSize(.small).tint(.white)
            Text(account.message ?? "Waiting for approval…").font(.callout).foregroundStyle(.secondary)
        }
        cancel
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
