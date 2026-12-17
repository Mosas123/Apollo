import SwiftUI
import UIKit

enum Mono {
    static let black = dynamic(light: 0xF2F2F5, dark: 0x08080A)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x121214)
    static let raised = dynamic(light: 0xFFFFFF, dark: 0x1A1A1D)
    static let elevated = dynamic(light: 0xE9E9EE, dark: 0x242428)
    static let line = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor.black.withAlphaComponent(0.08)
    })
    static let text = dynamic(light: 0x0A0A0B, dark: 0xFFFFFF)
    static let muted = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.62)
            : UIColor.black.withAlphaComponent(0.60)
    })
    static let faint = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.34)
            : UIColor.black.withAlphaComponent(0.38)
    })
    static let error = Color(hex: 0xFF453A)
    static let defaultAccent = Color(hex: 0x8B5CF6)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { trait in
            UIColor(hex: trait.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    func newUIDarken(_ amount: Double) -> Color {
        let ui = UIColor(self)
        var h: CGFloat = 0, s: CGFloat = 0, l: CGFloat = 0, a: CGFloat = 0
        ui.hslComponents(&h, &s, &l, &a)
        return Color(UIColor(hue: h, saturation: s, lightness: l * (1 - amount), alpha: a))
    }
}

extension UIColor {
    convenience init(hue: CGFloat, saturation: CGFloat, lightness: CGFloat, alpha: CGFloat) {
        let v = lightness + saturation * min(lightness, 1 - lightness)
        let sv = v == 0 ? 0 : 2 * (1 - lightness / v)
        self.init(hue: hue, saturation: sv, brightness: v, alpha: alpha)
    }

    func hslComponents(_ h: inout CGFloat, _ s: inout CGFloat, _ l: inout CGFloat, _ a: inout CGFloat) {
        var v: CGFloat = 0, sv: CGFloat = 0
        getHue(&h, saturation: &sv, brightness: &v, alpha: &a)
        l = v * (1 - sv / 2)
        s = (l == 0 || l == 1) ? 0 : (v - l) / min(l, 1 - l)
    }
}

struct MonoTextStyle: Sendable {
    let size: CGFloat
    let weight: Font.Weight
    let tracking: CGFloat
    let lineHeight: CGFloat

    var font: Font { .system(size: size, weight: weight, design: .default) }
    var lineSpacing: CGFloat { max(0, lineHeight - size * 1.19) }

    static let displayLarge = MonoTextStyle(size: 44, weight: .black, tracking: -1.6, lineHeight: 46)
    static let displayMedium = MonoTextStyle(size: 36, weight: .black, tracking: -1.2, lineHeight: 40)
    static let headlineLarge = MonoTextStyle(size: 30, weight: .bold, tracking: -0.9, lineHeight: 34)
    static let headlineMedium = MonoTextStyle(size: 26, weight: .bold, tracking: -0.7, lineHeight: 30)
    static let headlineSmall = MonoTextStyle(size: 22, weight: .bold, tracking: -0.5, lineHeight: 26)
    static let titleLarge = MonoTextStyle(size: 20, weight: .bold, tracking: -0.4, lineHeight: 24)
    static let titleMedium = MonoTextStyle(size: 16, weight: .semibold, tracking: -0.15, lineHeight: 21)
    static let titleSmall = MonoTextStyle(size: 14, weight: .semibold, tracking: -0.1, lineHeight: 18)
    static let bodyLarge = MonoTextStyle(size: 16, weight: .regular, tracking: -0.1, lineHeight: 22)
    static let bodyMedium = MonoTextStyle(size: 14, weight: .regular, tracking: 0, lineHeight: 19)
    static let bodySmall = MonoTextStyle(size: 12, weight: .regular, tracking: 0.1, lineHeight: 16)
    static let labelLarge = MonoTextStyle(size: 14, weight: .semibold, tracking: 0, lineHeight: 18)
    static let labelMedium = MonoTextStyle(size: 12, weight: .semibold, tracking: 0.2, lineHeight: 16)
    static let labelSmall = MonoTextStyle(size: 10, weight: .bold, tracking: 0.8, lineHeight: 14)
}

extension View {
    func mono(_ style: MonoTextStyle) -> some View {
        font(style.font).tracking(style.tracking).lineSpacing(style.lineSpacing)
    }
}

extension Animation {
    static func spring(ratio: Double, stiffness: Double) -> Animation {
        .interpolatingSpring(mass: 1, stiffness: stiffness, damping: 2 * stiffness.squareRoot() * ratio)
    }
}

func newUIFormatDuration(seconds: Int) -> String {
    let total = max(0, seconds)
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

func newUIFormatTime(_ time: TimeInterval) -> String {
    guard time.isFinite, time > 0 else { return "0:00" }
    return newUIFormatDuration(seconds: Int(time.rounded(.down)))
}

func newUIPlural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
    "\(n) \(n == 1 ? one : (many ?? one + "s"))"
}

// MARK: - Shared controls

struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(ratio: 0.7, stiffness: 600), value: configuration.isPressed)
    }
}

struct NewUIIconButton: View {
    let icon: String
    var size: CGFloat = 20
    var color: Color = Mono.text
    var frame: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: frame, height: frame)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.88))
    }
}

struct NewUIPillButton: View {
    let title: String
    var icon: String? = nil
    var filled = false
    var tint: Color = Mono.text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 13, weight: .bold))
                }
                Text(title).mono(.labelLarge)
            }
            .foregroundStyle(filled ? Mono.black : tint)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(filled ? tint : Mono.elevated, in: Capsule())
            .overlay(Capsule().stroke(Mono.line, lineWidth: filled ? 0 : 1))
        }
        .buttonStyle(PressStyle())
    }
}

struct NewUIChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .mono(.labelLarge)
                .foregroundStyle(selected ? Mono.black : Mono.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(selected ? Mono.text : Mono.elevated, in: Capsule())
        }
        .buttonStyle(PressStyle(scale: 0.94))
    }
}

struct NewUISectionHeader: View {
    let title: String
    var action: String? = nil
    var actionIcon: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        HStack {
            Text(title).mono(.titleLarge).foregroundStyle(Mono.text)
            Spacer()
            if let onAction {
                if let actionIcon {
                    Button(action: onAction) {
                        Image(systemName: actionIcon)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Mono.muted)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle(scale: 0.88))
                    .accessibilityLabel(action ?? title)
                } else if let action {
                    Button(action, action: onAction)
                        .mono(.labelLarge)
                        .foregroundStyle(Mono.muted)
                }
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.top, 26)
        .padding(.bottom, 10)
    }
}

struct NewUIEqualizerBars: View {
    var playing: Bool
    var color: Color
    var size: CGFloat = 16

    var body: some View {
        TimelineView(.animation(paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: size * 2 / 16) {
                ForEach(0..<3, id: \.self) { i in
                    let durations = [0.42, 0.30, 0.52]
                    let phase = (t / durations[i] + Double(i) * 0.37).truncatingRemainder(dividingBy: 2)
                    let tri = phase < 1 ? phase : 2 - phase
                    let start = 0.25 + Double(i) * 0.15
                    let h = playing ? start + (1 - start) * tri : 0.3 + Double(i) * 0.1
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color)
                        .frame(width: size * 4 / 16, height: size * h)
                }
            }
            .frame(width: size, height: size, alignment: .bottom)
        }
    }
}

struct NewUIArtwork: View {
    let url: String?
    var size: CGFloat
    var radius: CGFloat = 10
    var circle = false

    var body: some View {
        Group {
            if let url, !url.isEmpty {
                AsyncImageView(url: url)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Mono.elevated, Mono.raised],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.32, weight: .semibold))
                        .foregroundStyle(Mono.faint)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: circle ? size / 2 : radius, style: .continuous))
        .overlay {
            if !circle {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Mono.line, lineWidth: 0.5)
            }
        }
    }
}

struct NewUIFlexibleArtwork: View {
    let url: String?
    var circle = false

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            NewUIArtwork(url: url, size: side, radius: 12, circle: circle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

struct NewUIExplicitBadge: View {
    var body: some View {
        Text("E")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Mono.black)
            .frame(width: 15, height: 15)
            .background(Mono.muted.opacity(0.85), in: RoundedRectangle(cornerRadius: 3))
    }
}

struct NewUILoadingState: View {
    var body: some View {
        ProgressView()
            .controlSize(.large)
            .tint(Mono.muted)
            .frame(maxWidth: .infinity, minHeight: 180)
    }
}

struct NewUIMessageState: View {
    let icon: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: icon)
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(Mono.faint)
            Text(title)
                .mono(.titleMedium)
                .foregroundStyle(Mono.text)
                .multilineTextAlignment(.center)
                .padding(.top, 14)
            if let message {
                Text(message)
                    .mono(.bodyMedium)
                    .foregroundStyle(Mono.muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            }
            if let actionTitle, let onAction {
                NewUIPillButton(title: actionTitle, filled: true, action: onAction)
                    .padding(.top, 18)
            }
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 36)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Cards and rows

struct NewUIMediaCard: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case album, artist, playlist, podcast
    }

    let kind: Kind
    let id: String
    let title: String
    let subtitle: String?
    let artwork: String?

    var route: NewUIRoute {
        switch kind {
        case .album: .album(id)
        case .artist: .artist(id)
        case .playlist: .playlist(id)
        case .podcast: .podcastShow(id)
        }
    }

    var circle: Bool { kind == .artist }
}

struct NewUIMediaCardView: View {
    let card: NewUIMediaCard
    var width: CGFloat = 146

    var body: some View {
        VStack(alignment: card.circle ? .center : .leading, spacing: 8) {
            NewUIArtwork(url: card.artwork, size: width, radius: 12, circle: card.circle)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
            Text(card.title)
                .mono(.titleSmall)
                .foregroundStyle(Mono.text)
                .lineLimit(2)
                .multilineTextAlignment(card.circle ? .center : .leading)
            if let subtitle = card.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.muted)
                    .lineLimit(1)
                    .multilineTextAlignment(card.circle ? .center : .leading)
            }
        }
        .frame(width: width, alignment: card.circle ? .center : .leading)
    }
}

struct NewUITrackRow: View {
    let song: SongItem
    var index: Int? = nil
    var isCurrent: Bool = false
    var isPlaying: Bool = false
    var showArtwork: Bool = true
    var removeAction: (() -> Void)? = nil
    var removeIcon: String = "minus.circle"
    var removeLabel: String = "Remove from playlist"
    let onTap: () -> Void

    @ObservedObject private var likeStore = LikeStore.shared
    @State private var showAddToPlaylist = false

    private var liked: Bool { likeStore.isLiked(videoId: song.videoId) }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let index {
                    Group {
                        if isCurrent {
                            NewUIEqualizerBars(playing: isPlaying, color: Mono.text, size: 16)
                        } else {
                            Text("\(index + 1)")
                                .mono(.bodySmall)
                                .foregroundStyle(Mono.faint)
                                .frame(width: 16)
                        }
                    }
                    .frame(width: 24, alignment: .center)
                } else if showArtwork {
                    NewUIArtwork(url: song.thumbnailUrl, size: 48, radius: 8)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if song.isExplicit { NewUIExplicitBadge() }
                        Text(song.title)
                            .mono(.titleSmall)
                            .foregroundStyle(isCurrent ? Mono.text : Mono.text.opacity(0.94))
                            .lineLimit(1)
                    }
                    Text(song.artists.isEmpty ? "Unknown artist" : song.artists.map(\.name).joined(separator: ", "))
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            Spacer(minLength: 4)
            if song.duration > 0 {
                Text(newUIFormatDuration(seconds: song.duration))
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.faint)
                    .monospacedDigit()
            }
            if let removeAction {
                Button(role: .destructive, action: removeAction) {
                    Image(systemName: removeIcon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Mono.muted)
                        .frame(width: 30, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(removeLabel)
            }
            Button {
                Task { await likeStore.toggle(song: song) }
            } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(liked ? Color(hex: 0xFF4D6D) : Mono.muted)
                    .frame(width: 32, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(liked ? "Remove from liked songs" : "Like song")
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                showAddToPlaylist = true
            } label: {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
            Button {
                Task { await likeStore.toggle(song: song) }
            } label: {
                Label(liked ? "Unlike" : "Like", systemImage: liked ? "heart.slash" : "heart")
            }
            if let removeAction {
                Button(role: .destructive, action: removeAction) {
                    Label(removeLabel, systemImage: removeIcon)
                }
            }
        }
        .sheet(isPresented: $showAddToPlaylist) {
            NewUIAddToPlaylistSheet(song: song)
        }
    }
}
