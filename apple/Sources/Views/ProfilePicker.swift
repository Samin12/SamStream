// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct ProfilePicker: View {
    @Environment(ViewerProfiles.self) private var viewers
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var managing = false
    @State private var editing: ProfileDraft?
    @State private var halfOpen = false

    var body: some View {
        GeometryReader { proxy in
            let division = HingeMonitor.activeDivision(proxy, halfOpen: halfOpen)
            let across = (division?.width ?? 0) > (division?.height ?? 0)
            let x = across ? 0 : division?.maxX ?? 0
            let y = across ? division?.maxY ?? 0 : 0
            let width = max(1, proxy.size.width - x)
            let height = max(1, proxy.size.height - y)
            ZStack(alignment: .topLeading) {
                Film.ink.ignoresSafeArea()
                RadialGradient(colors: [Film.brand.opacity(0.24), .clear], center: .top,
                               startRadius: 0, endRadius: max(400, proxy.size.height * 0.8))
                    .ignoresSafeArea()
                if let division {
                    Wordmark(size: 28)
                        .frame(width: across ? width : max(1, division.minX),
                               height: across ? max(1, division.minY) : height)
                }
                ScrollView {
                    VStack(spacing: height < 480 ? 20 : 34) {
                        if division == nil && editing == nil { Wordmark(size: 22) }
                        if let editing {
                            ProfileEditor(draft: editing) { self.editing = nil }
                        } else {
                            Text(managing ? "Manage profiles" : "Who’s watching?")
                                .font(.largeTitle.bold()).tracking(-1.1)
                                .accessibilityAddTraits(.isHeader)
                            if !managing, !viewers.isDemo, viewers.active == nil, viewers.profiles.count == 1 {
                                Text("Sharing this sign-in? Add a profile to keep your favorites and watch progress separate on this device.")
                                    .font(.callout).foregroundStyle(Film.foreground)
                                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 390)
                            }
                            grid(width: max(1, width - 36), short: height < 480)
                            Button(managing ? "Done" : "Manage profiles",
                                   systemImage: managing ? "checkmark" : "pencil") {
                                managing.toggle()
                            }
                            .buttonStyle(FilmButton(kind: managing ? .bright : .dark))
                            .accessibilityIdentifier("profiles.manage")
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, height < 480 ? 16 : 30)
                    .frame(maxWidth: .infinity, minHeight: height)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: width, height: height).offset(x: x, y: y)
            }
        }
        .modifier(HingeMonitor(halfOpen: $halfOpen))
    }

    // Center each row, including the last one. Balance two rows rather than
    // leaving one profile by itself at the bottom of a nearly full screen.
    private func grid(width: CGFloat, short: Bool) -> some View {
        let showAdd = viewers.canAdd && !managing
        let count = viewers.profiles.count + (showAdd ? 1 : 0)
        let gap: CGFloat = width > 600 ? 24 : 14
        let minimum: CGFloat = typeSize.isAccessibilitySize ? 235 : 126
        let capacity = max(1, Int((width + gap) / (minimum + gap)))
        let rows = max(1, (count + capacity - 1) / capacity)
        let columns = max(1, (count + rows - 1) / rows)
        let tileWidth = min(152, (width + gap) / CGFloat(columns) - gap)
        let size = max(1, min(short ? 74 : 126, tileWidth - 14))
        return VStack(spacing: 24) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(alignment: .top, spacing: gap) {
                    ForEach(row * columns..<min((row + 1) * columns, count), id: \.self) { index in
                        if index < viewers.profiles.count {
                            let profile = viewers.profiles[index]
                            ProfileTile(profile: profile, size: size, managing: managing,
                                        isCurrent: viewers.active?.id == profile.id, isDemo: viewers.isDemo) {
                                if managing { editing = ProfileDraft(profile: profile, avatar: profile.avatar) }
                                else { viewers.select(profile) }
                            }
                            .frame(width: tileWidth)
                        } else {
                            ProfileTile(profile: nil, size: size) {
                                let used = Set(viewers.profiles.map(\.avatar))
                                editing = ProfileDraft(profile: nil, avatar: (0..<6).first { !used.contains($0) } ?? 0)
                            }
                            .frame(width: tileWidth)
                        }
                    }
                }
            }
        }
    }
}

private struct ProfileTile: View {
    let profile: ViewerProfile?
    let size: CGFloat
    var managing = false
    var isCurrent = false
    var isDemo = false
    let action: () -> Void
    @State private var hovered = false

    private var scope: String {
        if isDemo { return "Demo" }
        return profile?.isPrimary == true ? "Server profile" : "On this device"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        Button(action: action) {
            VStack(spacing: 12) {
                ZStack {
                    if let profile {
                        ProfileAvatar(avatar: profile.avatar, size: size)
                        if managing {
                            shape.fill(.black.opacity(0.46))
                            Image(systemName: "pencil").font(.system(size: size * 0.30, weight: .medium))
                        }
                    } else {
                        shape.fill(.white.opacity(0.065)).overlay(shape.strokeBorder(.white.opacity(0.12)))
                        Image(systemName: "plus").font(.system(size: size * 0.35, weight: .light))
                            .foregroundStyle(Film.highlight)
                                .accessibilityHidden(true)
                    }
                }
                .frame(width: size, height: size)
                .overlay(shape.inset(by: -4).strokeBorder(hovered ? Color.white : .clear, lineWidth: 2))
                .overlay(alignment: .bottomTrailing) {
                    if isCurrent && !managing {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: size * 0.24)).symbolRenderingMode(.palette)
                            .foregroundStyle(Film.ink, .white)
                            .background(Circle().fill(Film.ink).padding(-2))
                            .offset(x: 3, y: 3)
                    }
                }
                VStack(spacing: 4) {
                    Text(verbatim: profile?.name ?? "Add profile").font(.headline).privacySensitive(profile != nil)
                    if profile != nil {
                        Text(scope).font(.subheadline).foregroundStyle(Film.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white).frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: profile.map { (managing ? "Edit " : "") + $0.name } ?? "Add profile"))
        .accessibilityValue(profile == nil ? "" : scope)
        .accessibilityAddTraits(isCurrent && !managing ? .isSelected : [])
        .accessibilityIdentifier(profile == nil ? "profiles.add" : (managing ? "profiles.edit" : "profiles.select"))
    }
}

private struct ProfileDraft {
    let profile: ViewerProfile?
    let avatar: Int
}

private struct ProfileEditor: View {
    @Environment(ViewerProfiles.self) private var viewers
    let draft: ProfileDraft
    let close: () -> Void
    @State private var name: String
    @State private var avatar: Int
    @State private var problem: String?
    @State private var confirming = false
    @FocusState private var enteringName: Bool

    init(draft: ProfileDraft, close: @escaping () -> Void) {
        self.draft = draft
        self.close = close
        _name = State(initialValue: draft.profile?.name ?? "")
        _avatar = State(initialValue: draft.avatar)
    }

    private var explanation: String {
        if viewers.isDemo { return "Profiles and activity disappear when you exit the demo." }
        if draft.profile?.isPrimary == true {
            return "Favorites and watch progress sync with your server. Your profile name and avatar stay on this device."
        }
        return "Favorites, watch progress and version choices stay on this device. Anyone using SamStream here can switch profiles."
    }

    private var empty: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 20) {
            Text(draft.profile == nil ? "Add profile" : "Edit profile")
                .font(.title.bold()).tracking(-0.7).accessibilityAddTraits(.isHeader)
            HStack(spacing: 14) {
                ProfileAvatar(avatar: avatar, size: 54)
                TextField("Profile name", text: $name)
                    .textFieldStyle(.plain).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                    .autocorrectionDisabled().privacySensitive().focused($enteringName)
                    .padding(.horizontal, 14).frame(minHeight: 50)
                    .background(Film.panel, in: .rect(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(enteringName ? Film.accent : Film.divider))
                    .onChange(of: name) { _, value in
                        problem = nil
                        if value.count > 24 { name = String(value.prefix(24)) }
                    }
                    .onSubmit(save)
                    .accessibilityLabel("Profile name").accessibilityIdentifier("profiles.name")
            }
            VStack(spacing: 14) {
                Text("Choose an avatar").font(.subheadline.weight(.medium)).foregroundStyle(Film.foreground)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
                    ForEach(0..<6, id: \.self) { index in
                        Button { avatar = index } label: {
                            ProfileAvatar(avatar: index, size: 64)
                                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .inset(by: -5).strokeBorder(avatar == index ? Color.white : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ProfileAvatar.names[index])
                        .accessibilityAddTraits(avatar == index ? .isSelected : [])
                        .accessibilityIdentifier("profiles.avatar.\(index)")
                    }
                }.frame(maxWidth: 264)
            }
            Text(explanation).font(.callout).foregroundStyle(Film.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(Film.highlight)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions.fixedSize() }
                VStack(spacing: 12) { actions }
            }
            if let profile = draft.profile, !profile.isPrimary {
                Button("Remove profile", role: .destructive) { confirming = true }
                    .buttonStyle(.plain).foregroundStyle(.red).padding(.vertical, 8)
                    .accessibilityIdentifier("profiles.remove")
                    .confirmationDialog("Remove this profile?", isPresented: $confirming, titleVisibility: .visible) {
                        Button("Remove profile", role: .destructive) {
                            do {
                                try viewers.remove(profile)
                                close()
                            } catch { problem = error.localizedDescription }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This permanently removes its favorites, watch progress and saved choices from this device. Other profiles are unaffected.")
                    }
            }
        }
        .frame(maxWidth: 370)
    }

    @ViewBuilder private var actions: some View {
        Button("Cancel", action: close)
            .buttonStyle(FilmButton(kind: .dark)).keyboardShortcut(.cancelAction)
        Button(draft.profile == nil ? "Create profile" : "Save changes", action: save)
            .buttonStyle(FilmButton(kind: .bright)).disabled(empty)
            .keyboardShortcut(.defaultAction).accessibilityIdentifier("profiles.save")
    }

    private func save() {
        guard !empty else { return }
        do {
            if let profile = draft.profile {
                try viewers.edit(profile, name: name, avatar: avatar)
            } else {
                try viewers.add(name: name, avatar: avatar)
            }
            close()
        } catch { problem = error.localizedDescription }
    }
}

/// A small cast drawn in a 100-point square so each face stays recognizable
/// in both the profile chooser and the much smaller navigation button.
struct ProfileAvatar: View {
    let avatar: Int
    let size: CGFloat
    static let names = ["Violet visitor", "Mint cat", "Peach bear", "Golden sun", "Blue DJ", "Pink shades"]
    private static let colors: [(Color, Color, Color)] = [
        (Film.accent, Color(red: 0.25, green: 0.13, blue: 0.72), Film.highlight),
        (Color(red: 0.13, green: 0.78, blue: 0.64), Color(red: 0, green: 0.30, blue: 0.34),
         Color(red: 0.64, green: 1, blue: 0.85)),
        (Color(red: 1, green: 0.54, blue: 0.40), Color(red: 0.70, green: 0.12, blue: 0.30),
         Color(red: 1, green: 0.81, blue: 0.67)),
        (Color(red: 1, green: 0.77, blue: 0.18), Color(red: 0.99, green: 0.32, blue: 0.08),
         Color(red: 1, green: 0.94, blue: 0.56)),
        (Color(red: 0.19, green: 0.70, blue: 1), Color(red: 0.13, green: 0.20, blue: 0.76),
         Color(red: 0.64, green: 0.93, blue: 1)),
        (Color(red: 1, green: 0.43, blue: 0.68), Color(red: 0.62, green: 0.11, blue: 0.58),
         Color(red: 1, green: 0.76, blue: 0.92))
    ]

    var body: some View {
        let index = Self.colors.indices.contains(avatar) ? avatar : 0
        let (light, dark, face) = Self.colors[index]
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        Canvas { context, bounds in
            context.scaleBy(x: bounds.width / 100, y: bounds.height / 100)
            let ink = Color(red: 0.10, green: 0.07, blue: 0.20)
            func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
            }
            func arc(_ x: CGFloat, _ y: CGFloat, _ cx: CGFloat, _ cy: CGFloat,
                     _ endX: CGFloat, _ endY: CGFloat, _ width: CGFloat, _ color: Color) {
                var path = Path()
                path.move(to: CGPoint(x: x, y: y))
                path.addQuadCurve(to: CGPoint(x: endX, y: endY), control: CGPoint(x: cx, y: cy))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            oval(-17, -43, 99, 87, .white.opacity(0.09))
            oval(40, 12, 111, 114, dark.opacity(0.24))
            switch index {
            case 0:
                arc(48, 33, 48, 21, 64, 16, 4, face)
                oval(59, 9, 12, 12, .white)
            case 1:
                for x: CGFloat in [15, 85] {
                    arc(x, 55, x - 2, -3, 50, 48, 15, face)
                }
            case 2:
                for x: CGFloat in [10, 62] {
                    oval(x, 20, 28, 28, face)
                    oval(x + 6, 26, 16, 16, light)
                }
            case 3:
                for n in 0..<7 {
                    let angle = CGFloat(n) * .pi / 6
                    let x = cos(angle), y = sin(angle)
                    arc(50 + x * 45, 61 - y * 45, 50 + x * 48, 61 - y * 48,
                        50 + x * 51, 61 - y * 51, 5, face)
                }
            case 4:
                arc(10, 64, 12, 0, 50, 14, 7, ink)
                arc(50, 14, 88, 0, 90, 64, 7, ink)
            default:
                arc(46, 38, 47, 13, 72, 14, 9, face)
                arc(49, 38, 32, 28, 32, 15, 8, face)
            }
            oval(10, 26, 80, 94, face)
            if index == 4 {
                for x: CGFloat in [2, 84] {
                    let pad = Path(roundedRect: CGRect(x: x, y: 47, width: 14, height: 33), cornerRadius: 6)
                    context.fill(pad, with: .color(ink))
                }
            }
            for x: CGFloat in [32, 68] {
                if index == 5 {
                    arc(27, 53, 50, 50, 73, 53, 4, ink)
                    oval(x - 14, 42, 28, 25, ink)
                    arc(x - 6, 53, x - 4, 50, x - 2, 49, 3, .white.opacity(0.8))
                } else if index == 3 || (index == 2 && x == 68) {
                    arc(x - 5, 57, x, 48, x + 5, 57, 4.5, ink)
                } else {
                    oval(x - 5, 47, 10, 16, ink)
                    oval(x - 2, 49, 3.5, 3.5, .white)
                }
                oval(x - 8, 66, 16, 7, light.opacity(0.55))
            }
            if index == 1 || index == 2 {
                oval(45, 60, 10, 7, ink)
                arc(40, 69, 45, 76, 50, 66, 3, ink)
                arc(50, 66, 55, 76, 60, 69, 3, ink)
            } else {
                arc(40, 67, 50, 80, 60, 67, 4, ink)
            }
        }
        .frame(width: size, height: size)
        .background(LinearGradient(colors: [light, dark], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.23), lineWidth: 0.8))
        .accessibilityHidden(true)
    }
}
