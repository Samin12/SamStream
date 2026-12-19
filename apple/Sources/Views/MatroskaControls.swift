// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(VLCKit)
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// An overlay, independent of the decoder and its video surface. Folding moves
/// controls to the other pane without stopping playback or replacing the surface.
struct MatroskaControls<Surface: View, Header: View, Status: View>: View {
    let model: PlaybackController
    let tabletop: Bool
    @ViewBuilder let surface: () -> Surface
    @ViewBuilder let header: () -> Header
    @ViewBuilder let status: () -> Status

    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = true
    @State private var interaction = Date.now
    @State private var scrubPosition: Double?
    @State private var headerHeight: CGFloat = 52
    @State private var footerHeight: CGFloat = 112
    @State private var hoveringControls = false
    #if os(macOS)
    @State private var fullScreen = false
    #endif

    private var ready: Bool { model.stage == .watching && !model.stalled }
    private var seekable: Bool { model.duration.isFinite && model.duration > 0 }
    private var canHide: Bool {
        !tabletop && ready && phase == .active && model.playing && !model.buffering && !model.closing &&
            !voiceOver && !switchControl && scrubPosition == nil && !hoveringControls
    }
    private var visible: Bool { !tabletop && (revealed || !canHide) }
    private var embeddedCaptions: Bool {
        guard let track = model.choices.first(where: { $0.id == model.selectedTrack }) else { return false }
        if case .native = track.source { return true }
        return false
    }

    var body: some View {
        GeometryReader { proxy in
            let bottom = visible && ready ? footerHeight : 0
            ZStack {
                Color.black
                // Embedded subtitles are rendered inside the drawable. Give the
                // drawable the same clearance as a separately rendered sidecar.
                surface()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped().allowsHitTesting(false)
                    .overlay { if model.stage == .preparing { Color.black } }
                    .padding(.bottom, embeddedCaptions ? bottom : 0)
                if !tabletop { chrome(wide: proxy.size.width >= 520) }
                PlayerCaptions(model: model, minimumBottomInset: bottom + 10)
                status()
                    .padding(.top, visible ? headerHeight : 0)
                    .padding(.bottom, bottom)
            }
            .onContinuousHover { event in
                if case .active = event, !revealed || Date.now.timeIntervalSince(interaction) > 0.2 {
                    reveal()
                }
            }
        }
        .onChange(of: canHide) { _, _ in reveal() }
        .onChange(of: model.selectedTrack) { _, _ in reveal() }
        .onChange(of: phase) { _, phase in
            if phase != .active { scrubPosition = nil; hoveringControls = false }
        }
        .onChange(of: tabletop) { _, _ in
            scrubPosition = nil
            hoveringControls = false
            reveal()
        }
        // A new interaction cancels the old deadline. No timers outlive a dismissal or version change.
        .task(id: canHide && revealed ? interaction : nil) {
            guard canHide && revealed else { return }
            do { try await Task.sleep(for: .seconds(3.5)) } catch { return }
            if !Task.isCancelled && canHide { revealed = false }
        }
        #if os(iOS)
        .statusBarHidden(!visible && !tabletop)
        .persistentSystemOverlays(visible || tabletop ? .automatic : .hidden)
        #elseif os(macOS)
        .onAppear { fullScreen = NSApp.mainWindow?.styleMask.contains(.fullScreen) == true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if note.object as? NSWindow === NSApp.mainWindow { fullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if note.object as? NSWindow === NSApp.mainWindow { fullScreen = false }
        }
        #endif
    }

    @ViewBuilder private func chrome(wide: Bool) -> some View {
        Color.clear.contentShape(.rect)
            #if os(macOS)
            .onTapGesture(count: 2) { toggleFullScreen() }
            .onTapGesture { togglePlayback() }
            #else
            .onTapGesture {
                if visible && canHide { revealed = false } else { reveal() }
            }
            #endif
            .accessibilityHidden(true)
        VStack(spacing: 0) {
            header()
                .background(.linearGradient(colors: [.black.opacity(0.8), .black.opacity(0.32)],
                                            startPoint: .top, endPoint: .bottom))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                .onHover { hoveringControls = $0 }
            Spacer(minLength: 0)
            if ready {
                transport(wide: wide)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
                    .onHover { hoveringControls = $0 }
            }
        }
        .opacity(visible ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: visible)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
    }

    private func transport(wide: Bool) -> some View {
        Group {
            if wide {
                HStack(spacing: 18) {
                    buttons
                    timeline
                    #if os(macOS)
                    fullScreenButton
                    #endif
                }
            } else {
                VStack(spacing: 2) {
                    timeline
                    buttons
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, wide ? 24 : 16)
        .padding(.vertical, 9)
        .background(.linearGradient(colors: [.black.opacity(0.35), .black.opacity(0.88)],
                                    startPoint: .top, endPoint: .bottom))
    }

    private var buttons: some View {
        HStack(spacing: 14) {
            Button { jump(-15) } label: {
                Image(systemName: "gobackward.15").frame(width: 44, height: 44).contentShape(.rect)
            }
            .disabled(!seekable).opacity(seekable ? 1 : 0.4)
            .keyboardShortcut(.leftArrow, modifiers: [])
            .accessibilityLabel("Back 15 seconds").accessibilityIdentifier("player.backward")
            .help("Back 15 seconds (←)")
            Button { togglePlayback() } label: {
                Image(systemName: model.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.black).frame(width: 48, height: 48)
                    .background(.white, in: Circle()).contentShape(.circle)
            }
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(model.playing ? "Pause" : "Play")
            .accessibilityIdentifier("player.toggle")
            .help(model.playing ? "Pause (Space)" : "Play (Space)")
            Button { jump(15) } label: {
                Image(systemName: "goforward.15").frame(width: 44, height: 44).contentShape(.rect)
            }
            .disabled(!seekable).opacity(seekable ? 1 : 0.4)
            .keyboardShortcut(.rightArrow, modifiers: [])
            .accessibilityLabel("Forward 15 seconds").accessibilityIdentifier("player.forward")
            .help("Forward 15 seconds (→)")
        }
        .font(.title2.weight(.medium))
    }

    private var timeline: some View {
        HStack(spacing: 10) {
            let elapsed = PlayerClock.label(scrubPosition ?? model.position)
            Text(elapsed).fixedSize().accessibilityHidden(seekable)
            if seekable {
                let total = PlayerClock.label(model.duration)
                Slider(value: playhead, in: 0...model.duration, onEditingChanged: scrub)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Playback position")
                    .accessibilityValue("\(elapsed) of \(total)")
                    .accessibilityIdentifier("player.position")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: jump(15)
                        case .decrement: jump(-15)
                        @unknown default: break
                        }
                    }
                Text(total).fixedSize().accessibilityHidden(true)
            } else {
                Spacer(minLength: 0)
            }
        }
        .font(.caption.weight(.medium).monospacedDigit())
    }

    // Preview locally while dragging. Commit once on release. Keyboard and
    // accessibility changes without a drag should seek immediately.
    private var playhead: Binding<Double> {
        Binding(get: {
            min(model.duration, max(0, scrubPosition ?? model.position))
        }, set: { seconds in
            if scrubPosition != nil { scrubPosition = seconds }
            else { model.seek(to: seconds); reveal() }
        })
    }

    private func scrub(_ editing: Bool) {
        if editing {
            scrubPosition = playhead.wrappedValue
        } else if let target = scrubPosition {
            model.seek(to: target)
            scrubPosition = nil
        }
        reveal()
    }

    private func jump(_ seconds: Double) {
        guard ready && seekable else { return }
        let target = min(model.duration, max(0, (scrubPosition ?? model.position) + seconds))
        if scrubPosition != nil { scrubPosition = target }
        else { model.seek(to: target) }
        reveal()
    }

    private func togglePlayback() {
        guard ready else { return }
        model.toggle()
        reveal()
    }

    private func reveal() {
        revealed = true
        interaction = .now
    }

    #if os(macOS)
    private var fullScreenButton: some View {
        Button { toggleFullScreen() } label: {
            Image(systemName: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.title3.weight(.semibold)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .keyboardShortcut("f", modifiers: [])
        .accessibilityLabel(fullScreen ? "Exit full screen" : "Enter full screen")
        .accessibilityIdentifier("player.fullScreen")
        .help(fullScreen ? "Exit full screen (F)" : "Enter full screen (F)")
    }

    private func toggleFullScreen() {
        reveal()
        NSApp.mainWindow?.toggleFullScreen(nil)
    }
    #endif
}
#endif
