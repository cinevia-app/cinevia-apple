import CineviaControl
import CineviaProtocol
import SwiftUI

// Building blocks of the new UI (design docs/ui-design, task Engine 51): dimensions and fonts per platform,
// technical badges from the versions, background layer with the design's gradients, wordmark (logo or title),
// button styles white and glass, landscape card with progress. The poster tile is `Tile` (library view).

// MARK: - Dimensions and fonts

/// Dimensions of the design (1920 x 1080 points, Apple TV) per platform. tvOS 1:1, Mac about 0.55, iPhone/iPad via text
/// styles (Dynamic Type).
enum Mass {
    #if os(tvOS)
    static let rand: CGFloat = 90
    static let rowSpacing: CGFloat = 36
    static let posterWidth: CGFloat = 180
    static let cardWidth: CGFloat = 330
    static let headerHeight: CGFloat = 800
    static let headerWidth: CGFloat = 820
    static let detailPoster: CGFloat = 300
    static let buttonPadding = EdgeInsets(top: 18, leading: 40, bottom: 18, trailing: 40)
    static let buttonRadius: CGFloat = 14
    #elseif os(macOS)
    static let rand: CGFloat = 40
    static let rowSpacing: CGFloat = 20
    static let posterWidth: CGFloat = 128
    static let cardWidth: CGFloat = 240
    static let headerHeight: CGFloat = 520
    static let headerWidth: CGFloat = 560
    static let detailPoster: CGFloat = 200
    static let buttonPadding = EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20)
    static let buttonRadius: CGFloat = 9
    #else
    static let rand: CGFloat = 20
    static let rowSpacing: CGFloat = 14
    static let posterWidth: CGFloat = 112
    static let cardWidth: CGFloat = 220
    static let headerHeight: CGFloat = 520
    static let headerWidth: CGFloat = 600
    static let detailPoster: CGFloat = 130
    static let buttonPadding = EdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)
    static let buttonRadius: CGFloat = 12
    #endif
}

/// Fonts of the design: tvOS in points as in the design, Mac at a fixed smaller size, iOS as a text style (grows with
/// Dynamic Type).
enum AppFont {
    static func f(_ tv: CGFloat, mac: CGFloat, ios: Font.TextStyle, _ weight: Font.Weight = .regular) -> Font {
        #if os(tvOS)
        .system(size: tv, weight: weight)
        #elseif os(macOS)
        .system(size: mac, weight: weight)
        #else
        .system(ios, weight: weight)
        #endif
    }

    /// Title in the header of the start page (104, 800) and the detail page (88, 800)
    static var headerTitle: Font { f(104, mac: 52, ios: .largeTitle, .heavy) }
    static var detailTitle: Font { f(88, mac: 44, ios: .largeTitle, .heavy) }
    /// Eyebrow "New in the Library" (22, 600, letter-spaced)
    static var eyebrow: Font { f(22, mac: 12, ios: .caption, .semibold) }
    /// Meta line and short text (26 and 25 respectively)
    static var meta: Font { f(26, mac: 15, ios: .subheadline) }
    static var shortText: Font { f(26, mac: 15, ios: .body) }
    /// Director and cast (22)
    static var sideLine: Font { f(22, mac: 13, ios: .footnote) }
    /// Buttons (26, 700 or 600)
    static var buttonNode: Font { f(26, mac: 14, ios: .headline, .bold) }
    /// Heading of a row (30, 700) and of the version (28)
    static var row: Font { f(30, mac: 18, ios: .title3, .bold) }
    /// Badge (19, 700)
    static var badge: Font { f(19, mac: 11, ios: .caption2, .bold) }
    /// Card: title (22, 600), rest (19)
    static var cardTitle: Font { f(22, mac: 13, ios: .subheadline, .semibold) }
    static var cardDetail: Font { f(19, mac: 11, ios: .caption) }
    /// Poster in the grid: title (19, 600), year (16), format badge (15, 700)
    static var posterTitle: Font { f(19, mac: 12, ios: .caption, .semibold) }
    static var posterYear: Font { f(16, mac: 11, ios: .caption2) }
    static var formatBadge: Font { f(15, mac: 10, ios: .caption2, .bold) }
    /// Collection: header (52, 800), count (24), chips (21, 600)
    static var libraryHeader: Font { f(52, mac: 28, ios: .largeTitle, .heavy) }
    static var count: Font { f(24, mac: 14, ios: .subheadline) }
    static var chip: Font { f(21, mac: 13, ios: .subheadline, .semibold) }
    /// Columns of the detail page: heading (19, 600, letter-spaced), content (23)
    static var columnHeader: Font { f(19, mac: 11, ios: .caption, .semibold) }
    static var column: Font { f(23, mac: 13, ios: .subheadline) }
    /// Version: name (26, 700), technical details (20), file (18)
    static var versionName: Font { f(26, mac: 15, ios: .headline, .bold) }
    static var variantTech: Font { f(20, mac: 12, ios: .subheadline) }
    static var versionFile: Font { f(18, mac: 11, ios: .caption) }
}

// MARK: - Technical details

/// Badges and version names from the versions' technical details. Pure functions (tests `TechnikAbzeichenTests`); nothing
/// is invented: no video, no resolution; no audio track, no audio; DTS-HD without "MA" (the details do not say whether
/// it is Master Audio).
enum TechBadges {
    /// Format class of a version: 4K UHD (from 3000 pixels width or 2000 height), Blu-ray (HD: from 1200 x 700), DVD (SD,
    /// MPEG-2 or VIDEO_TS). Name as in the design ("4K UHD", "Blu-ray"); for an HD file that does not come from a disc,
    /// "Blu-ray" still stands for the HD class (design, Owner 11.12.). HD DVD only if the server says so (`tech.disc_format`).
    enum Format: String, CaseIterable, Comparable {
        case dvd, hddvd, bd, uhd

        /// Server value in `TitleSummary.formats` (uhd, bluray, hddvd, dvd); the app skips unknown values
        init?(server: String) {
            switch server.lowercased() {
            case "uhd", "4k", "uhd_bluray", "uhd-bluray": self = .uhd
            case "bluray", "blu-ray", "bd": self = .bd
            case "hddvd": self = .hddvd
            case "dvd": self = .dvd
            default: return nil
            }
        }
        var short: String {
            switch self {
            case .uhd: "4K"
            case .bd: "BD"
            case .hddvd: "HD DVD"
            case .dvd: "DVD"
            }
        }
        var name: String {
            switch self {
            case .uhd: "4K UHD"
            case .bd: "Blu-ray"
            case .hddvd: "HD DVD"
            case .dvd: "DVD"
            }
        }
        /// Identifier of the chips (`format:4k`)
        var identifier: String { self == .uhd ? "4k" : rawValue }
        static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
        private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    }

    static func format(_ d: File) -> Format? {
        if d.kind == .videoTsFolder || d.tech.container == .mpegPs { return .dvd }
        guard let v = d.tech.video else { return nil }
        if v.width >= 3000 || v.height >= 2000 { return .uhd }
        if v.width >= 1200 || v.height >= 700 { return d.tech.discFormat == .hddvd ? .hddvd : .bd }
        return .dvd
    }

    /// Best format class of the title (across all versions)
    static func format(_ t: Title) -> Format? { t.variants.compactMap(format).max() }

    /// Format from the list: only DVD can be told without technical details (`conversion` exists only for titles with a
    /// DVD version)
    static func format(_ k: TitleSummary) -> Format? { formats(k)?.max() ?? (k.conversion != nil ? .dvd : nil) }

    /// Formats of the versions from the title list (server from task 68, field `formats`, e.g. `[uhd, bluray, dvd]`);
    /// nil for older servers without the field: then as before only DVD from `conversion` and loaded titles
    static func formats(_ k: TitleSummary) -> Set<Format>? {
        guard let values = ListFormat.values(k) else { return nil }
        return Set(values.compactMap(Format.init(server:)))
    }

    /// "4K", "1080p", "720p", "SD"
    static func resolution(_ v: Tech.Video) -> String {
        if v.width >= 3000 || v.height >= 2000 { return "4K" }
        if v.width >= 1800 || v.height >= 1000 { return "1080p" }
        if v.width >= 1200 || v.height >= 700 { return "720p" }
        return "SD"
    }

    /// "Dolby Vision", "HDR10+", "HDR10", "HLG"; SDR without a badge
    static func hdr(_ v: Tech.Video) -> String? {
        let h = v.hdr
        if h.contains(where: { [.dv5, .dv7, .dv8].contains($0) }) { return "Dolby Vision" }
        if h.contains(.hdr10plus) { return "HDR10+" }
        if h.contains(.hdr10) { return "HDR10" }
        if h.contains(.hlg) { return "HLG" }
        return nil
    }

    /// Best audio of a version: "Dolby Atmos", "Dolby TrueHD 7.1", "DTS-HD 5.1", "LPCM 5.1", "Dolby Digital Plus 5.1",
    /// "DTS 5.1", "Dolby Digital 5.1", "AAC 2.0"
    static func audio(_ t: Tech) -> String? {
        func rank(_ a: AudioTrack) -> Int {
            switch a.codec {
            case .truehd: 9
            case .dtshd: 8
            case .pcm: 7
            case .flac, .alac: 6
            case .eac3: 5
            case .dts: 4
            case .ac3: 3
            case .opus: 2
            case .aac: 1
            default: 0
            }
        }
        guard let a = t.audio.max(by: { (rank($0), $0.channels ?? 0) < (rank($1), $1.channels ?? 0) }) else { return nil }
        return audioName(a)
    }

    static func audioName(_ a: AudioTrack) -> String {
        if a.atmos == true { return "Dolby Atmos" }
        let name: String = switch a.codec {
        case .truehd: "Dolby TrueHD"
        case .eac3: "Dolby Digital Plus"
        case .ac3: "Dolby Digital"
        default: Playability.name(a.codec)
        }
        return a.channels.map { "\(name) \(Playability.channels($0))" } ?? name
    }

    /// Badges of a version (detail page): resolution, HDR, video codec, audio
    static func forVersion(_ d: File) -> [String] {
        var r: [String] = []
        if let v = d.tech.video {
            r.append(resolution(v))
            if let h = hdr(v) { r.append(h) }
            r.append(Playability.name(v.codec))
        }
        if let t = audio(d.tech) { r.append(t) }
        return r
    }

    /// Badges of a title (start page header): resolution, HDR and audio of the best version, plus "2 versions"
    static func forTitle(_ t: Title) -> [String] {
        let best = t.variants.max { a, b in
            let fa = format(a), fb = format(b)
            if fa != fb { return (fa ?? .dvd) < (fb ?? .dvd) }
            return (a.tech.video.flatMap(hdr) == nil ? 0 : 1) < (b.tech.video.flatMap(hdr) == nil ? 0 : 1)
        }
        var r: [String] = []
        if let b = best {
            if let v = b.tech.video {
                r.append(resolution(v))
                if let h = hdr(v) { r.append(h) }
            }
            if let audio = audio(b.tech) { r.append(audio) }
        }
        let n = visibleVersions(t.variants).count
        if n > 1 { r.append(String(localized: "\(n) versions")) }
        return r
    }

    /// Versions to choose from: without pure audio tracks (mka) and without conversions whose original plays on this
    /// device (the conversion of a DVD then appears as its own version, otherwise twice). Order: best first.
    static func visibleVersions(_ all: [File]) -> [File] {
        all.filter { $0.kind != .mka }
    }

    /// Name of the version in the picker: format class, plus the server's label ("60 fps", "umgewandelt")
    static func versionName(_ d: File) -> String {
        let f = format(d)?.name ?? d.tech.container.rawValue.uppercased()
        guard let b = d.label?.trimmingCharacters(in: .whitespaces), !b.isEmpty, b != f else {
            return d.role == .conversion ? "\(f) · \(String(localized: "converted"))" : f
        }
        return "\(f) · \(b)"
    }

    /// "3840 × 2160 · HEVC 10-bit · HDR10"
    static func variantTech(_ d: File) -> String {
        guard let v = d.tech.video else { return d.tech.container.rawValue.uppercased() }
        let bit = (v.profile?.contains("10") == true) ? " 10-bit" : ""
        return ["\(v.width) × \(v.height)", Playability.name(v.codec) + bit, TechLines.hdr(v.hdr)].joined(separator: " · ")
    }

    /// "The Odyssey 4K.mkv · 91 GB" (name of the first storage location, size)
    static func versionFile(_ d: File) -> String {
        let name = d.locations.first.map { ($0.path as NSString).lastPathComponent }
        let size = d.size.map { $0.formatted(.byteCount(style: .file)) }
        return [name, size].compactMap { $0 }.joined(separator: " · ")
    }

    /// "German DTS 5.1 · English DTS-HD 5.1"
    static func audioText(_ t: Tech) -> String {
        t.audio.map { a in
            [a.language.map(language), audioName(a)].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: " · ")
    }

    /// "German (2) · English · French (2)" (tracks counted per language, in the file's order)
    static func subtitleText(_ t: Tech) -> String {
        var row: [String] = [], number: [String: Int] = [:]
        for u in t.subtitles {
            let s = u.language.map(language) ?? String(localized: "Unknown")
            if number[s] == nil { row.append(s) }
            number[s, default: 0] += 1
        }
        return row.map { number[$0]! > 1 ? "\($0) (\(number[$0]!))" : $0 }.joined(separator: " · ")
    }

    /// Language name without code: "German"
    static func language(_ code: String) -> String {
        let short = Language.short(code)
        guard !short.isEmpty, let n = Locale.current.localizedString(forLanguageCode: short) else { return code }
        return n.prefix(1).uppercased() + n.dropFirst()
    }
}

// MARK: - Badges

/// Technical badge: border 2 pt, corners 6, bold small font. VoiceOver reads "Technical: 4K".
struct Badge: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(AppFont.badge)
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .padding(.horizontal, Self.contentPadding.width)
            .padding(.vertical, Self.contentPadding.height)
            .overlay(RoundedRectangle(cornerRadius: Self.corner).stroke(Palette.badgeBorder, lineWidth: Self.rand))
            .accessibilityLabel(String(localized: "Technical: \(text)"))
            .identifier("badge:\(text)")
    }

    #if os(tvOS)
    static let contentPadding = CGSize(width: 12, height: 5)
    static let corner: CGFloat = 6
    static let rand: CGFloat = 2
    #else
    static let contentPadding = CGSize(width: 7, height: 3)
    static let corner: CGFloat = 4
    static let rand: CGFloat = 1.5
    #endif
}

/// `ForEach` for use inside `ViewThatFits`. There iOS 18 calls the content closure on its render thread; a closure that belongs to the
/// main actor ends the app (crash report of 29 Dec 2026, iPhone XS Max). This one belongs to no actor and only hands out views that the
/// main actor has built before.
struct ReadyRow<ID: Hashable & Sendable, Item: View>: View {
    struct Entry: Identifiable {
        let id: ID
        let view: Item
    }
    private let entries: [Entry]

    init(_ ids: some Sequence<ID>, @ViewBuilder _ view: (ID) -> Item) { entries = ids.map { .init(id: $0, view: view($0)) } }

    var body: some View { Self.row(entries) }

    nonisolated static func row(_ entries: [Entry]) -> ForEach<[Entry], ID, Item> { ForEach(entries) { $0.view } }
}

/// Badges in a line that wraps (iPhone)
struct BadgeRow: View {
    let texts: [String]

    var body: some View {
        if !texts.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { ReadyRow(texts) { Badge(text: $0) } }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { ReadyRow(texts.prefix(2)) { Badge(text: $0) } }
                    HStack(spacing: 8) { ReadyRow(texts.dropFirst(2)) { Badge(text: $0) } }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// Format badge at the top right of the poster ("4K", "BD", "HD DVD", "DVD"): dark background 72 %
struct FormatBadge: View {
    let format: TechBadges.Format

    var body: some View {
        Text(verbatim: format.short)
            .font(AppFont.formatBadge)
            .foregroundStyle(Palette.text)
            .padding(.horizontal, Self.contentPadding.width).padding(.vertical, Self.contentPadding.height)
            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
            .padding(Self.distance)
            .accessibilityHidden(true)
    }

    #if os(tvOS)
    static let contentPadding = CGSize(width: 8, height: 3)
    static let distance: CGFloat = 8
    #else
    static let contentPadding = CGSize(width: 5, height: 2)
    static let distance: CGFloat = 5
    #endif
}

// MARK: - Background

/// Background layer of the start page and detail page: the background image sharp and full-bleed, above it the two
/// gradients of the design (left to right, bottom into the base). Without a background image (title names none, 404,
/// loading): the poster heavily blurred and darkened, otherwise a calm gradient in the base; never an empty black block.
/// The background image is only requested if `Title.images.backdrop` names it (older servers do not name it).
struct BackgroundLayer: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let titleID: String
    /// `Title.images.backdrop` is named
    let hasBackground: Bool
    /// Poster for the fallback (identifier in the poster store, for episodes that of the series)
    let posterID: String?
    enum Kind { case start, detail }
    var kind: Kind = .start

    var body: some View {
        let image: CGImage? = if hasBackground, case .image(let b)? = ui.backdrop.snapshot(titleID) { b } else { nil }
        let poster: CGImage? = if image == nil, let p = posterID, case .image(let b)? = ui.poster.snapshot(p) { b } else { nil }
        ZStack {
            Palette.reason
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .init(horizontal: .center, vertical: .top))
                    .transition(.opacity)
                    .identifier("background")
                    .onAppear { if kind == .start { Speed.mark(.headerImage) } }
            } else if let poster {
                // Fallback: poster soft and dark as a surface (on the right, where the image would otherwise be)
                // A poster shrunk to 24 px, smoothly upscaled: looks like heavy blur without every draw
                // (focus, control screenshot) computing a screen-sized blur (Engine 51 item 7)
                Image(decorative: BlurredImage.small(poster), scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .overlay(Color.black.opacity(0.35))
                    .transition(.opacity)
                    .identifier("background_poster")
            } else {
                // Calm surface: slight glow at the top right
                RadialGradient(colors: [Palette.surface2, Palette.reason], center: .init(x: 0.8, y: 0.1), startRadius: 0, endRadius: 900)
            }
            gradients
        }
        .clipped()
        .animation(.easeInOut(duration: 0.35), value: image.map(ObjectIdentifier.init))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear(perform: request)
        .onChange(of: titleID) { request() }
        .onChange(of: hasBackground) { request() }
    }

    private func request() {
        if hasBackground { ui.backdrop.request(titleID, server) }
        if let p = posterID { ui.poster.request(p, server) }
    }

    @ViewBuilder private var gradients: some View {
        let g = Palette.reason
        switch kind {
        case .start:
            // 90deg: 0.92 -> 0.55 at 38 % -> 0 at 65 %; at the bottom from 47.5 % of the height into the base (92 %)
            LinearGradient(stops: [.init(color: g.opacity(0.92), location: 0), .init(color: g.opacity(0.55), location: 0.38),
                                   .init(color: g.opacity(0), location: 0.65)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: g.opacity(0), location: 0.475), .init(color: g, location: 0.475 + 0.525 * 0.92)],
                           startPoint: .top, endPoint: .bottom)
        case .detail:
            LinearGradient(stops: [.init(color: g.opacity(0.96), location: 0), .init(color: g.opacity(0.8), location: 0.42),
                                   .init(color: g.opacity(0.25), location: 0.75), .init(color: g.opacity(0.1), location: 1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: g.opacity(0), location: 0.61), .init(color: g.opacity(0.95), location: 0.61 + 0.39 * 0.7)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    #if os(tvOS)
    static let blurRadius: CGFloat = 60
    #else
    static let blurRadius: CGFloat = 40
    #endif
}

/// Title as a logo (image kind `logo`, only if `Title.images.logo` names it), otherwise as text. VoiceOver reads the title
/// (heading) in both cases. Identifier `header_title`; with logo `header_logo`.
struct TitleWordmark: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let titleID: String
    let name: String
    let hasLogo: Bool
    let typeface: Font
    var logoHeight: CGFloat = Self.baseHeight

    var body: some View {
        let logo: CGImage? = if hasLogo, case .image(let b)? = ui.logos.snapshot(titleID) { b } else { nil }
        Group {
            if let logo {
                Image(decorative: logo, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: Mass.headerWidth * 0.75, maxHeight: logoHeight, alignment: .leading)
                    .shadow(color: .black.opacity(0.5), radius: 12)
                    .identifier("header_logo")
            } else {
                Text(name)
                    .font(typeface)
                    .tracking(-0.02 * Self.trackingBasis)
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .shadow(color: .black.opacity(0.35), radius: 10)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isHeader)
        .identifier("header_title")
        .onAppear { if hasLogo { ui.logos.request(titleID, server) } }
        .onChange(of: titleID) { if hasLogo { ui.logos.request(titleID, server) } }
    }

    #if os(tvOS)
    static let baseHeight: CGFloat = 220
    static let trackingBasis: CGFloat = 100
    #else
    static let baseHeight: CGFloat = 120
    static let trackingBasis: CGFloat = 50
    #endif
}

// MARK: - Buttons

/// Button style white (Play) and glass (Details, Chapters, Watchlist): white with dark text or white 16 % with
/// light text. tvOS: raised with focus (1.08) with a shadow like the system; glass then turns white.
struct AppButtonStyle: ButtonStyle {
    enum Kind { case white, glass }
    var kind: Kind = .glass

    func makeBody(configuration: Configuration) -> some View { Content(configuration: configuration, kind: kind) }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isFocused) private var focus
        @Environment(\.isEnabled) private var active
        #if !os(tvOS)
        @State private var isHovered = false
        #endif

        var body: some View {
            #if os(tvOS)
            let bright = kind == .white || focus
            #else
            let bright = kind == .white
            #endif
            label
                .font(AppFont.buttonNode)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .foregroundStyle(bright ? Palette.surface : Palette.text)
                .padding(Mass.buttonPadding)
                .background(RoundedRectangle(cornerRadius: Mass.buttonRadius, style: .continuous)
                    // Glass on a dark base: white 16 % alone left too little contrast over bright images (audit)
                    .fill(bright ? Palette.text : Palette.glass)
                    .background(RoundedRectangle(cornerRadius: Mass.buttonRadius, style: .continuous)
                        .fill(bright ? Color.clear : Palette.reason.opacity(0.75))))
                .opacity(active ? 1 : 0.5)
                #if os(tvOS)
                .scaleEffect(configuration.isPressed ? 0.97 : focus ? 1.08 : 1)
                .shadow(color: .black.opacity(focus ? 0.45 : 0), radius: focus ? 18 : 0, y: focus ? 10 : 0)
                .animation(.easeOut(duration: 0.15), value: focus)
                #else
                .brightness(configuration.isPressed ? -0.08 : isHovered ? 0.06 : 0)
                .onHover { isHovered = $0 }
                .contentShape(RoundedRectangle(cornerRadius: Mass.buttonRadius))
                #endif
        }

        /// Full width; on a narrow iPhone smaller type instead of being cut off at the edge (the German "Resume S01E02" next to
        /// the poster in the series header was)
        @ViewBuilder private var label: some View {
            #if os(tvOS)
            configuration.label.fixedSize(horizontal: true, vertical: false)
            #else
            ViewThatFits(in: .horizontal) {
                configuration.label.fixedSize(horizontal: true, vertical: false)
                configuration.label.minimumScaleFactor(0.7)
            }
            #endif
        }
    }
}

/// Chip of the collection (format, sorting) and of the version picker: selected white with dark text, otherwise glass
/// 12 %; tvOS with focus white and raised.
struct ChipStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View { Content(configuration: configuration, selected: selected) }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focus

        var body: some View {
            #if os(tvOS)
            let bright = selected || focus
            #else
            let bright = selected
            #endif
            configuration.label
                .font(AppFont.chip)
                .foregroundStyle(bright ? Palette.surface : Palette.text)
                .padding(.horizontal, Self.contentPadding.width).padding(.vertical, Self.contentPadding.height)
                .background(Capsule().fill(bright ? Palette.text : Palette.chip))
                .contentShape(Capsule())
                #if os(tvOS)
                .scaleEffect(configuration.isPressed ? 0.97 : focus ? 1.08 : 1)
                .shadow(color: .black.opacity(focus ? 0.4 : 0), radius: focus ? 12 : 0, y: focus ? 6 : 0)
                .animation(.easeOut(duration: 0.15), value: focus)
                #else
                .brightness(configuration.isPressed ? -0.08 : 0)
                #endif
        }

        #if os(tvOS)
        static let contentPadding = CGSize(width: 22, height: 10)
        #else
        static let contentPadding = CGSize(width: 14, height: 6)
        #endif
    }
}

/// Poster and card on tvOS: raised (1.08) with a soft shadow like the system's cards, without parallax (it
/// stuttered on the Apple TV, finding 16). On iOS and macOS no effect of its own (pointer: `hoverEffect`, selection: frame).
struct PosterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Content(configuration: configuration) }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focus

        var body: some View {
            configuration.label
                #if os(tvOS)
                .scaleEffect(configuration.isPressed ? 0.97 : focus ? 1.08 : 1)
                .shadow(color: .black.opacity(focus ? 0.55 : 0), radius: focus ? 22 : 0, y: focus ? 14 : 0)
                .animation(.easeOut(duration: 0.18), value: focus)
                #else
                .opacity(configuration.isPressed ? 0.85 : 1)
                #endif
        }
    }
}

// MARK: - Rows

/// Heading of a row (30, 700)
struct RowHeader: View {
    let text: String
    var body: some View {
        Text(text).font(AppFont.row).foregroundStyle(Palette.text)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Mass.rand)
    }
}

/// Row that runs to the edge: scrolling horizontally, on the left aligned with the page margin, on the right up to the
/// screen edge
struct Row<Content: View>: View {
    let title: String
    var distance: CGFloat = Mass.rowSpacing
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Self.headerSpacing) {
            RowHeader(text: title)
            ScrollView(.horizontal, showsIndicators: false) {
                // Only what is (nearly) in view: thirty tiles per row were built at every launch and every change of the section
                LazyHStack(alignment: .top, spacing: distance) { content() }
                    .padding(.horizontal, Mass.rand)
                    .padding(.vertical, Self.focusSpace)
            }
            .scrollClipDisabled()
        }
        // The whole width is a focus area: from a long row, "down" also leads into a short row below whose
        // posters are only on the left (otherwise there was nothing below the focus, and tvOS stayed put)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        #if os(tvOS)
        .focusSection()
        #endif
    }

    #if os(tvOS)
    static var headerSpacing: CGFloat { 0 }
    /// Room for the raise (1.08) and the shadow
    static var focusSpace: CGFloat { 22 }
    #else
    static var headerSpacing: CGFloat { 8 }
    static var focusSpace: CGFloat { 4 }
    #endif
}

// MARK: - Landscape card

/// "Continue Watching" card: 16:9 image (the title's background if `Title.images` names it, otherwise the poster soft
/// and dark with the poster in front), progress at the bottom, title and rest below. Loads the title (header only) on
/// appearing, to know whether there is a background.
struct LandscapeCard: View, Equatable {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @FocusState private var hasFocus: Bool
    let titleID: String
    let name: String
    let rest: String
    let fraction: Double?
    /// Poster (identifier in the poster store), for episodes that of the series
    let posterID: String
    let identifier: String
    let focus: FocusState<String?>.Binding
    let action: () -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.titleID == b.titleID && a.name == b.name && a.rest == b.rest && a.fraction == b.fraction && a.posterID == b.posterID
            && a.identifier == b.identifier
    }

    var body: some View {
        let st = ui.titleState(titleID)
        let hasBackground = st.title?.images?.backdrop != nil
        VStack(alignment: .leading, spacing: Self.textSpacing) {
            Button(action: action) {
                image(hasBackground: hasBackground)
                    .frame(width: Mass.cardWidth, height: Mass.cardWidth * 9 / 16)
                    .overlay(alignment: .bottom) { progress }
                    .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Self.corner).stroke(Palette.text, lineWidth: ui.selection == identifier ? 3 : 0))
                    .contentShape(RoundedRectangle(cornerRadius: Self.corner))
            }
            .buttonStyle(PosterButtonStyle())
            #if os(iOS)
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: Self.corner))
            .hoverEffect(.lift)
            #endif
            .focused(focus, equals: identifier)
            .focused($hasFocus)
            .identifier(identifier)
            .accessibilityLabel(name)
            .accessibilityValue([rest, fraction.map { String(localized: "\(Int(($0 * 100).rounded())) percent watched") }].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityAddTraits(ui.selection == identifier ? .isSelected : [])
            Text(name).font(AppFont.cardTitle).foregroundStyle(Palette.text).lineLimit(1)
            if !rest.isEmpty { Text(rest).font(AppFont.cardDetail).foregroundStyle(Palette.secondary2).lineLimit(1) }
        }
        .frame(width: Mass.cardWidth, alignment: .leading)
        .task(id: titleID) { await st.loadHeader(server) }
        .onAppear { Speed.mark(.tile) }
    }

    @ViewBuilder private func image(hasBackground: Bool) -> some View {
        let hg: CGImage? = if hasBackground, case .image(let b)? = ui.cards.snapshot(titleID) { b } else { nil }
        ZStack {
            Palette.surface2
            if let hg {
                Image(decorative: hg, scale: 1).resizable().aspectRatio(contentMode: .fill)
            } else {
                // Fallback: poster soft as a surface, the poster itself in front on the left
                let p: CGImage? = if case .image(let b)? = ui.poster.snapshot(posterID) { b } else { nil }
                if let p {
                    Image(decorative: BlurredImage.small(p, width: 16), scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .overlay(Color.black.opacity(0.35))
                    HStack {
                        Image(decorative: p, scale: 1).resizable().aspectRatio(2 / 3, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6)).padding(Self.corner)
                        Spacer(minLength: 0)
                    }
                } else {
                    Text(name).font(AppFont.cardTitle).foregroundStyle(Palette.beside).multilineTextAlignment(.center)
                        .lineLimit(3).padding(12)
                }
            }
        }
        .onAppear {
            ui.poster.request(posterID, server)
            if hasBackground { ui.cards.request(titleID, server) }
        }
        .onChange(of: hasBackground) { _, yes in if yes { ui.cards.request(titleID, server) } }
    }

    @ViewBuilder private var progress: some View {
        if let fraction {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule().fill(Palette.text).frame(width: max(Self.bars, (g.size.width) * fraction))
                }
            }
            .frame(height: Self.bars)
            .padding(.horizontal, Self.barMargin)
            .padding(.bottom, Self.barMargin * 0.85)
            .accessibilityHidden(true)
        }
    }

    #if os(tvOS)
    static let corner: CGFloat = 12
    static let bars: CGFloat = 6
    static let barMargin: CGFloat = 14
    static let textSpacing: CGFloat = 10
    #else
    static let corner: CGFloat = 9
    static let bars: CGFloat = 4
    static let barMargin: CGFloat = 9
    static let textSpacing: CGFloat = 5
    #endif
}

extension View {
    /// Library always dark (base #07080A), also in light mode on iOS and macOS
    func uiBackground(_ color: Color = Palette.reason) -> some View {
        background(color.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
    }
}


/// Heavily downscaled version of an image as a replacement for `.blur` on large surfaces: computed once and cached,
/// only upscaled when drawing (bilinear, hence soft)
enum BlurredImage {
    nonisolated(unsafe) private static let store: NSCache<AnyObject, CGImage> = {
        let c = NSCache<AnyObject, CGImage>()
        c.countLimit = 64
        return c
    }()

    static func small(_ image: CGImage, width: Int = 24) -> CGImage {
        if let k = store.object(forKey: image) { return k }
        let height = max(1, Int((Double(width) * Double(image.height) / Double(max(1, image.width))).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let k = ctx.makeImage() else { return image }
        store.setObject(k, forKey: image)
        return k
    }
}


/// The only place that reads the format field of the title list: `TitleSummary.formats` (server 2d73f82, task 68; values
/// `uhd`, `bluray`, `hddvd`, `dvd`, best first; missing without a version with video and for older servers: then as before).
enum ListFormat {
    static func values(_ k: TitleSummary) -> [String]? { k.formats }
}
