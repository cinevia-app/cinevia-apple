import CineviaEngine
import CineviaProtocol
import CineviaControl
import SwiftUI

// Header of the detail page (design docs/ui-design/Detail.dc.html, task Engine 51 item 4): poster on the left, title
// or logo, meta with age rating, badges of the chosen version, synopsis, director and cast (only if the server
// provides them), buttons Play/Resume, Chapters, Watchlist; below that the version picker and the columns audio,
// subtitles and matching of the chosen version. Identifiers: `play:<file>`, `next:<file>`, `kapitel_zeigen`,
// `remember`, `variant:<file>`, `column:audio`, `column:subtitles`, `column:match`, `meta:…`, `tmdb_hint`.

struct DetailHeader: View {
    @Environment(AppUI.self) private var ui
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    @Environment(RemoteHandset.self) private var remote
    #endif
    let snapshot: TitleState
    let title: Title
    let focus: FocusState<String?>.Binding
    let onPlay: (File, Double?) -> Void
    let showChapters: (String) -> Void
    /// Notice below the buttons (check matching)
    var hint: AnyView? = nil

    var body: some View {
        let s = snapshot
        let f = s.selectedVersion
        VStack(alignment: .leading, spacing: Self.section) {
            up(f)
            if !ui.profile.isChild {
                if !s.variants.isEmpty { versionPicker(f) }
                if let f { columns(f) }
            }
            attributions
        }
        .padding(.horizontal, Self.rand)
        .padding(.top, Self.up)
        .padding(.bottom, Self.down)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { Speed.contentShown(snapshot.id) }
    }

    // MARK: Top: poster and text

    @ViewBuilder private func up(_ f: File?) -> some View {
        let header = TitleView.header(title)
        let m = title.metadata
        // iPhone (compact): poster above the text, otherwise to the left of it
        #if os(iOS)
        let isCompact = width == .compact
        #else
        let isCompact = false
        #endif
        let poster = isCompact ? Self.posterCompact : Mass.detailPoster
        let arrangement = isCompact ? AnyLayout(VStackLayout(alignment: .leading, spacing: Self.distance))
                                : AnyLayout(HStackLayout(alignment: .top, spacing: Self.posterSpacing))
        arrangement {
            PosterImage(titleID: title.images?.poster.flatMap(PosterCache.series(off:)) ?? title.id, name: title.identity.title,
                       year: title.identity.year, fallback: title.identity.series.map(Series.key), place: "detail")
                .frame(width: poster)
                .background(Palette.surface2)
                .clipShape(RoundedRectangle(cornerRadius: Self.posterCornerRadius, style: .continuous))
                .shadow(color: .black.opacity(0.6), radius: 30, y: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Self.distance) {
                if let u = header.subLine {
                    Text(u).font(AppFont.eyebrow).tracking(2).textCase(.uppercase).foregroundStyle(Palette.text.opacity(0.7))
                        .identifier("meta:episode")
                }
                TitleWordmark(titleID: title.id, name: header.subLine == nil ? title.identity.title : header.title, hasLogo: title.images?.logo != nil && header.subLine == nil,
                                typeface: AppFont.detailTitle, logoHeight: TitleWordmark.baseHeight * 0.85)
                MetaRow(title: title)
                if let f, !ui.profile.isChild { BadgeRow(texts: TechBadges.forVersion(f)) }
                if let o = m?.originalTitle, o != title.identity.title {
                    Text("Original title: \(o)").font(AppFont.sideLine).foregroundStyle(Palette.secondary2).identifier("meta:original_title")
                }
                if let text = StartHeaderText.content(title) {
                    Text(text.value).font(AppFont.shortText).foregroundStyle(Palette.text.opacity(0.85)).lineSpacing(Self.lines)
                        .lineLimit(Self.contentLines).fixedSize(horizontal: false, vertical: true)
                        .identifier("meta:\(text.field)")
                }
                people(m)
                buttonList(f)
                if let hint { hint }
            }
            .frame(maxWidth: Self.textWidth, alignment: .leading)
        }
    }

    @ViewBuilder private func people(_ m: Title.Metadata?) -> some View {
        let director = m?.director?.filter { !$0.isEmpty } ?? []
        let with = m?.cast?.filter { !$0.isEmpty } ?? []
        if !director.isEmpty || !with.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if !director.isEmpty {
                    Text("Director: \(director.joined(separator: ", "))").identifier("meta:director")
                }
                if !with.isEmpty {
                    Text("With: \(with.prefix(8).joined(separator: ", "))").lineLimit(2).identifier("meta:cast")
                }
            }
            .font(AppFont.sideLine).foregroundStyle(Palette.secondary2)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func buttonList(_ f: File?) -> some View {
        let s = snapshot
        VStack(alignment: .leading, spacing: 10) {
            // If the row does not fit (iPhone), the buttons are stacked
            #if os(tvOS)
            // tvOS always one row (design; left/right between the buttons), beyond the text width if necessary
            HStack(spacing: Self.buttonSpacing) { buttonRow(f) }
                .fixedSize(horizontal: true, vertical: false)
                .focusSection()
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Self.buttonSpacing) { buttonRow(f) }
                VStack(alignment: .leading, spacing: Self.buttonSpacing) { buttonRow(f) }
            }
            #endif
            if let f {
                // The encrypted image has its own hint with the other discs (LibraryView.headerHints)
                ForEach(Playability(f.tech).reasons.filter { $0 != EncryptedDisc.text }, id: \.self) {
                    Text($0).font(AppFont.sideLine).foregroundStyle(Color.warningText)
                }
            }
        }
        .padding(.top, 8)
    }

    @ViewBuilder private func buttonRow(_ f: File?) -> some View {
        let s = snapshot
                if let f {
                    let sp = Playability(f.tech)
                    if let w = s.resumePosition(f.id), sp.variant {
                        Button { onPlay(f, w) } label: { Label("Resume from \(TimeFormat.text(w))", systemImage: "play.fill") }
                            .buttonStyle(AppButtonStyle(kind: .white))
                            .focused(focus, equals: "continue:\(f.id)")
                            .identifier("continue:\(f.id)")
                        Button("From the Beginning") { onPlay(f, nil) }
                            .buttonStyle(AppButtonStyle(kind: .glass))
                            .focused(focus, equals: "play:\(f.id)")
                            .identifier("play:\(f.id)")
                    } else if sp.variant {
                        Button { onPlay(f, nil) } label: { Label("Play", systemImage: "play.fill") }
                            .buttonStyle(AppButtonStyle(kind: .white))
                            .focused(focus, equals: "play:\(f.id)")
                            .identifier("play:\(f.id)")
                    } else if sp.needsConversion, s.convert != nil {
                        // Not a dead end: leads to the card below, which starts the conversion or shows its progress
                        Button { focus.wrappedValue = "transcode_create" } label: { Label("Convert before playing", systemImage: "gearshape.2") }
                            .buttonStyle(AppButtonStyle(kind: .glass))
                            .focused(focus, equals: "play:\(f.id)")
                            .identifier("play:\(f.id)")
                    } else {
                        // Stay focusable (tvOS): without focus the page could not be scrolled; the warning color says why
                        Button {} label: { Label("Not playable on this device", systemImage: "exclamationmark.triangle") }
                            .buttonStyle(AppButtonStyle(kind: .glass))
                            .foregroundStyle(Color.warningText)
                            .focused(focus, equals: "play:\(f.id)")
                            .identifier("play:\(f.id)")
                    }
                    #if os(iOS)
                    // Starts over there, nothing here; same mint as the remote card
                    if let p = remote.available {
                        Button { Task { await remote.playThere(title.id, position: s.resumePosition(f.id)) } } label: {
                            Label("Play on \(p.name)", systemImage: "tv")
                        }
                        .buttonStyle(RemoteButton(there: true))
                        .identifier("remote:play_there")
                    }
                    #endif
                    if !(s.chapters[f.id] ?? []).isEmpty {
                        Button("Chapters") { showChapters(f.id) }
                            .buttonStyle(AppButtonStyle(kind: .glass))
                            .focused(focus, equals: "chapter_show")
                            .identifier("chapter_show")
                    }
                }
                // Stay side by side even where the other buttons are stacked (iPhone)
                HStack(spacing: Self.buttonSpacing) {
                    if ui.watchlist.available {
                        WatchlistButton(titleID: title.id)
                            .buttonStyle(AppButtonStyle(kind: .glass))
                            .focused(focus, equals: "remember")
                    }
                    if !ui.continueWatching.notSupported {
                        Menu { WatchedMenu(titleID: title.id) } label: {
                            // The text gives the button the height of its neighbors; on tvOS the identifier has to be on the label
                            Text(verbatim: "  ").overlay { Image(systemName: "ellipsis") }
                                .accessibilityElement().accessibilityLabel("More").accessibilityIdentifier("more")
                        }
                        .buttonStyle(AppButtonStyle(kind: .glass))
                        .focused(focus, equals: "more")
                        .identifier("more")
                    }
                }
                ReleaseButton(item: .title(title.id), name: title.identity.title)
                    .buttonStyle(AppButtonStyle(kind: .glass))
                    .focused(focus, equals: "kids_release")
    }

    // MARK: Version picker

    @ViewBuilder private func versionPicker(_ selected: File?) -> some View {
        VStack(alignment: .leading, spacing: Self.distance) {
            Text("Edition").font(AppFont.row).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Self.buttonSpacing) {
                    ForEach(snapshot.variants, id: \.id) { f in
                        let on = f.id == selected?.id
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { snapshot.selected = f.id }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(TechBadges.versionName(f)).font(AppFont.versionName)
                                Text(TechBadges.variantTech(f)).font(AppFont.variantTech).opacity(0.75)
                                let d = TechBadges.versionFile(f)
                                if !d.isEmpty { Text(d).font(AppFont.versionFile).opacity(0.6).lineLimit(1) }
                            }
                            .frame(width: Self.versionWidth, alignment: .leading)
                        }
                        .buttonStyle(VersionStyle(selected: on))
                        .focused(focus, equals: "version:\(f.id)")
                        .identifier("version:\(f.id)")
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityHint(String(localized: "Selects this version: playback, audio, subtitles and matching follow it."))
                    }
                }
                .padding(.vertical, Row<EmptyView>.focusSpace)
            }
            .scrollClipDisabled()
            #if os(tvOS)
            .focusSection()
            // Focus on a version selects it (like the system's segments on tvOS)
            .onChange(of: focus.wrappedValue) { _, f in
                if let f, f.hasPrefix("version:") { snapshot.selected = String(f.dropFirst(8)) }
            }
            #endif
        }
    }

    // MARK: Columns

    @ViewBuilder private func columns(_ f: File) -> some View {
        let audio = TechBadges.audioText(f.tech)
        let ut = TechBadges.subtitleText(f.tech)
        let z = Self.matchingText(title, f)
        let side = HStack(alignment: .top, spacing: Self.columnSpacing) {
            column(String(localized: "Audio"), audio.isEmpty ? String(localized: "no audio track") : audio, "audio")
            column(String(localized: "Subtitles"), ut.isEmpty ? String(localized: "none") : ut, "subtitles")
            column(String(localized: "Identification"), z, "match")
        }
        #if os(tvOS)
        // Always fits; trying both arrangements cost a fifth of the time the page takes to open
        side
        #else
        ViewThatFits(in: .horizontal) {
            side
            VStack(alignment: .leading, spacing: Self.distance) {
                column(String(localized: "Audio"), audio.isEmpty ? String(localized: "no audio track") : audio, "audio")
                column(String(localized: "Subtitles"), ut.isEmpty ? String(localized: "none") : ut, "subtitles")
                column(String(localized: "Identification"), z, "match")
            }
        }
        #endif
    }

    private func column(_ header: String, _ text: String, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(header).font(AppFont.columnHeader).tracking(2).textCase(.uppercase).foregroundStyle(Palette.secondary2)
            Text(text).font(AppFont.column).foregroundStyle(Palette.text).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: Self.columnMin, idealWidth: Self.columnMin, maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .identifier("column:\(id)")
    }

    /// "Confirmed · disc title “THE_ODYSSEY” · runtime 2:52:36 matches" (status of the matching, disc title from the evidence,
    /// runtime of this version against the expected one; the evidence's tolerance, otherwise 180 s)
    static func matchingText(_ t: Title, _ f: File) -> String {
        let i = t.identity
        var r = [MatchingSection.name(i.status).prefix(1).uppercased() + MatchingSection.name(i.status).dropFirst()]
        if let d = i.evidence.first(where: { $0.field == .discTitle }) {
            r.append(String(localized: "Disc title “\(EvidenceRow.value(d.value, d.field))”"))
        }
        if let duration = f.tech.duration {
            let expected = i.runtimeExpected ?? t.metadata?.runtime
            let tolerance = i.evidence.first { $0.field == .runtime }?.tolerance ?? 180
            if let expected {
                r.append(abs(duration - expected) <= tolerance ? String(localized: "Runtime \(TimeFormat.text(duration)) matches")
                         : String(localized: "Runtime \(TimeFormat.text(duration)) instead of \(TimeFormat.text(expected))"))
            } else {
                r.append(String(localized: "Runtime \(TimeFormat.text(duration))"))
            }
        }
        let doubts = i.evidence.filter { $0.matches == false }.count
        if doubts > 0 { r.append(String(localized: "\(doubts) pieces of evidence do not match")) }
        return r.joined(separator: " · ")
    }

    // MARK: Credits

    @ViewBuilder private var attributions: some View {
        let b = title.images
        VStack(alignment: .leading, spacing: 6) {
            if b?.poster != nil, let n = b?.posterAttribution { ImageCreditsRow(attribution: n) }
            if b?.backdrop != nil, let n = b?.backdropAttribution {
                ImageCreditsRow(attribution: n, identifier: "image_credits_background", backdrop: true)
            }
            if Self.hasTMDB(title) { TMDBNotice() }
        }
    }

    /// Images or data from TMDB: credit of poster or background from TMDB, a logo (only from TMDB), or TMDB among
    /// the metadata sources
    static func hasTMDB(_ t: Title) -> Bool {
        let b = t.images
        return b?.posterAttribution?.source == "tmdb" || (b?.backdrop != nil && b?.backdropAttribution?.source == "tmdb")
            || b?.posterOrigin == "tmdb" || b?.logo != nil || t.metadata?.sources?.contains("tmdb") == true
    }

    #if os(tvOS)
    /// The page's list has about 80 pt of margin itself on tvOS; together the 90 of the design
    static let posterCompact: CGFloat = Mass.detailPoster
    static let rand: CGFloat = 10
    static let up: CGFloat = 70
    static let down: CGFloat = 30
    static let section: CGFloat = 40
    static let distance: CGFloat = 18
    static let posterSpacing: CGFloat = 56
    static let posterCornerRadius: CGFloat = 14
    static let textWidth: CGFloat = 1000
    static let lines: CGFloat = 10
    static let contentLines = 5
    static let buttonSpacing: CGFloat = 22
    static let versionWidth: CGFloat = 464
    static let columnSpacing: CGFloat = 40
    static let columnMin: CGFloat = 400
    #elseif os(macOS)
    static let posterCompact: CGFloat = Mass.detailPoster
    static let rand: CGFloat = Mass.rand
    static let up: CGFloat = 30
    static let down: CGFloat = 20
    static let section: CGFloat = 24
    static let distance: CGFloat = 10
    static let posterSpacing: CGFloat = 32
    static let posterCornerRadius: CGFloat = 10
    static let textWidth: CGFloat = 640
    static let lines: CGFloat = 4
    static let contentLines = 6
    static let buttonSpacing: CGFloat = 12
    static let versionWidth: CGFloat = 280
    static let columnSpacing: CGFloat = 28
    static let columnMin: CGFloat = 200
    #else
    static let posterCompact: CGFloat = 130
    static let rand: CGFloat = 4
    static let up: CGFloat = 16
    static let down: CGFloat = 16
    static let section: CGFloat = 22
    static let distance: CGFloat = 10
    static let posterSpacing: CGFloat = 16
    static let posterCornerRadius: CGFloat = 10
    static let textWidth: CGFloat = 640
    static let lines: CGFloat = 3
    static let contentLines = 8
    static let buttonSpacing: CGFloat = 10
    static let versionWidth: CGFloat = 230
    static let columnSpacing: CGFloat = 20
    static let columnMin: CGFloat = 180
    #endif
}

/// Header texts: episode description, plot (TMDB), otherwise short description (Wikidata); with their field for the identifier
enum StartHeaderText {
    static func content(_ t: Title) -> (field: String, value: String)? {
        let m = t.metadata
        for (k, v) in [("episode_description", m?.episodeDescription), ("content", m?.content), ("description", m?.description)] {
            if let v = v?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { return (k, v) }
        }
        return nil
    }
}

/// Card of a version: selected white with dark text, otherwise white 10 %; tvOS raised with focus
struct VersionStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View { Content(configuration: configuration, selected: selected) }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focus

        var body: some View {
            configuration.label
                .multilineTextAlignment(.leading)
                .foregroundStyle(selected ? Palette.surface : Palette.text)
                .padding(.horizontal, Self.contentPadding.width).padding(.vertical, Self.contentPadding.height)
                .background(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).fill(selected ? Palette.text : Palette.versionOff))
                .overlay(RoundedRectangle(cornerRadius: Self.corner).stroke(Palette.text.opacity(focus && !selected ? 0.9 : 0), lineWidth: 3))
                .contentShape(RoundedRectangle(cornerRadius: Self.corner))
                #if os(tvOS)
                .scaleEffect(configuration.isPressed ? 0.98 : focus ? 1.05 : 1)
                .shadow(color: .black.opacity(focus ? 0.45 : 0), radius: focus ? 18 : 0, y: focus ? 10 : 0)
                .animation(.easeOut(duration: 0.15), value: focus)
                #endif
        }

        #if os(tvOS)
        static let contentPadding = CGSize(width: 28, height: 22)
        static let corner: CGFloat = 16
        #else
        static let contentPadding = CGSize(width: 16, height: 12)
        static let corner: CGFloat = 12
        #endif
    }
}

/// TMDB notice (TMDB's terms), as soon as the server provides images or data from TMDB. The TMDB logo comes
/// before it if the app ships it (asset `TMDBLogo`; the owner supplies the file according to TMDB's brand rules).
struct TMDBNotice: View {
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            #if os(macOS)
            if NSImage(named: "TMDBLogo") != nil { Image("TMDBLogo").resizable().scaledToFit().frame(height: 14).accessibilityLabel("TMDB") }
            #else
            if UIImage(named: "TMDBLogo") != nil { Image("TMDBLogo").resizable().scaledToFit().frame(height: Self.logo).accessibilityLabel("TMDB") }
            #endif
            Text(verbatim: TMDB.hint).font(AppFont.versionFile).foregroundStyle(Palette.secondary2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .identifier("tmdb_hint")
    }

    #if os(tvOS)
    static let logo: CGFloat = 22
    #else
    static let logo: CGFloat = 14
    #endif
}
