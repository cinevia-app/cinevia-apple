import CineviaControl
import CineviaEngine
import CineviaProtocol
import SwiftUI

/// Entry in the settings and the switch of the playback log
struct PerformanceSection: View {
    @Environment(AppUI.self) private var ui
    @Environment(AppSettings.self) private var settings
    @Environment(ServerConnection.self) private var server

    var body: some View {
        @Bindable var e = settings
        if server.paired {
            Section {
                Button("Check Performance …") { ui.performance.open = true }
                    .identifier("performance_open")
                Toggle("Keep a Playback Log", isOn: $e.playbackLog)
                    .identifier("app.playback_log")
            } header: {
                Text("Performance")
            } footer: {
                Text("The check finds out what slows down playback: disk, server, network or this device. The playback log notes stalls and their cause. It stays on your server for 30 days.")
            }
        }
    }
}

/// The way of a film from the disk to the screen, what is measured on it, and what that means.
///
/// Identifiers: performance_start, performance_cancel, performance_state (progress), performance_result, performance_finding:<code>,
/// performance_playable:<class>, performance_details, performance_export, performance_history, performance_report:<id>,
/// performance_delete, performance_unsupported, performance_away, performance_failure
struct PerformanceView: View {
    @Environment(AppUI.self) private var ui
    @Environment(AppSettings.self) private var settings
    @Environment(ServerConnection.self) private var server
    @Environment(PlaybackEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var calm
    @FocusState private var focus: String?
    @State private var showsDetails = false
    @State private var asksDelete = false
    @State private var showsAll = false

    var body: some View {
        let l = ui.performance
        PerformanceStage(tone: l.isRunning ? nil : l.shown?.result.map { PerformanceReportBuilder.verdict($0).tone }) { narrow in
            content(l, narrow)
        }
        .performanceTitle("Performance")
        .task { await l.load(server) }
        .task(id: l.history.count) { await l.loadTitles(server) { ui.approval.shows(ui.approval.verdict($0)) } }
        .onDisappear {
            ui.performance.cancel()
            // The export lies on top of this page; it is not left then
            if !ui.performance.exportOpen { ui.performance.open = false }
        }
        .confirmationDialog("Delete the results and the playback log?", isPresented: $asksDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await l.deleteHistory(server) } }
            Button("Cancel", role: .cancel) {}
        }
        .focusSync($focus)
    }

    @ViewBuilder private func content(_ l: PerformanceStore, _ narrow: Bool) -> some View {
        switch l.phase {
        case .unsupported:
            message(String(localized: "This server cannot do the performance check yet. Please update it."), "performance_unsupported")
        case .away:
            message(String(localized: "The performance check works only at home, in the same network as the server."), "performance_away")
        case .running(let p):
            PerformanceRunning(p: p, live: l.live, narrow: narrow)
            HStack { button("Cancel", "performance_cancel", "xmark") { l.cancel() } }.performanceFocusSection()
        case .idle, .failure, .done:
            if case .failure(let t) = l.phase { message(t, "performance_failure") }
            if let r = l.shown, let m = r.check, let x = r.result {
                PerformanceVerdict(card: PerformanceReportBuilder.verdict(x), subtitle: PerformanceReportBuilder.subtitle(r)).identifier("performance_result")
                actions(l, "Check Again", white: false)
                PerformanceChain(nodes: PerformanceNode.all(m, x), narrow: narrow).padding(.vertical, narrow ? 8 : 20)
                result(m, x, narrow)
            } else {
                PerformanceIntro()
                actions(l, "Start Check", white: true)
                PerformanceChain(nodes: PerformanceNode.all(nil, nil), narrow: narrow).padding(.vertical, narrow ? 8 : 30)
            }
            history(l, narrow)
        }
    }

    // MARK: Parts

    private func message(_ t: String, _ id: String) -> some View {
        PerformanceFindingCard(c: .init(t, tone: .warning)).identifier(id).performanceFocus()
    }

    private func button(_ text: LocalizedStringKey, _ id: String, _ symbol: String, white: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(text, systemImage: symbol) }
            .buttonStyle(AppButtonStyle(kind: white ? .white : .glass))
            .controllable(id, focus: $focus)
    }

    @ViewBuilder private func actions(_ l: PerformanceStore, _ text: LocalizedStringKey, white: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Self.gap) { buttons(l, text) }
                VStack(alignment: .leading, spacing: 10) { buttons(l, text) }
            }
            if engine.state == .playing { note("The check starts when no film is playing.") }
            else if white { note("Takes about a minute, longer with several disks. Nothing is changed. Nobody should be watching meanwhile.") }
            if case .done(let o) = l.phase, !o.stored { note("The result could not be stored on the server.") }
        }
        .performanceFocusSection()
    }

    @ViewBuilder private func buttons(_ l: PerformanceStore, _ text: LocalizedStringKey) -> some View {
        button(text, "performance_start", "gauge.with.dots.needle.67percent", white: true) { l.start(server, matchFrameRate: settings.matchFrameRate) }
            .disabled(engine.state == .playing)
        if l.shown != nil || !l.history.isEmpty {
            button("Export …", "performance_export", "square.and.arrow.up") {
                l.export.scope = l.shown == nil ? .all : .shown
                l.exportOpen = true
            }
        }
    }

    private func note(_ t: LocalizedStringKey) -> some View { PerformanceNote(text: t) }

    static var gap: CGFloat {
        #if os(tvOS)
        28
        #else
        12
        #endif
    }

    @ViewBuilder private func result(_ m: PerformanceMeasurement, _ x: PerformanceResult, _ narrow: Bool) -> some View {
        if !x.findings.isEmpty {
            PerformanceHeading(text: String(localized: "Also Worth Knowing"))
            ForEach(Array(x.findings.enumerated()), id: \.offset) { _, f in
                PerformanceFindingCard(c: PerformanceReportBuilder.card(f), symbol: Self.symbol(f.area)).identifier("performance_finding:\(f.code.rawValue)").performanceFocus()
            }
        }
        PerformanceHeading(text: String(localized: "What Plays on This Device"))
        PerformanceGrid(columns: narrow ? 1 : 3) {
            ForEach(Array(PerformanceReportBuilder.meters(m, x).enumerated()), id: \.offset) { i, c in
                PerformanceMeterCard(m: c).identifier("performance_playable:\(x.playable[i].kind.rawValue)").performanceFocus()
            }
        }
        if let c = PerformanceReportBuilder.curve(m) {
            PerformanceHeading(text: String(localized: "Speed Second by Second"))
            PerformanceChart(c: c).identifier("performance_curve").performanceFocus()
        }
        PerformanceHeading(text: String(localized: "Measured"))
        let tiles = PerformanceReportBuilder.tiles(m)
        PerformanceGrid(columns: PerformanceTile.columns(tiles.count, narrow: narrow)) {
            ForEach(Array(tiles.enumerated()), id: \.offset) { _, c in PerformanceTile(c: c).performanceFocus() }
        }
        button(showsDetails ? "Hide Measurements" : "Show All Measurements", "performance_details", showsDetails ? "chevron.up" : "chevron.down") { showsDetails.toggle() }
            .performanceFocusSection()
        if showsDetails {
            PerformanceGrid(columns: narrow ? 1 : 2) {
                ForEach(Array(PerformanceReportBuilder.details(m).enumerated()), id: \.offset) { _, g in PerformanceRows(title: g.title, rows: g.rows).performanceFocus() }
            }
        }
    }

    @ViewBuilder private func history(_ l: PerformanceStore, _ narrow: Bool) -> some View {
        if !l.history.isEmpty {
            PerformanceHeading(text: String(localized: "Last 30 Days")).identifier("performance_history").padding(.top, 20)
            if let t = PerformanceReportBuilder.trend(l.history.filter { $0.result != nil }, like: l.shown) { PerformanceChart(c: t).identifier("performance_trend").performanceFocus() }
            let logs = l.history.compactMap(\.playback)
            if !logs.isEmpty {
                let tiles = PerformanceReportBuilder.playbackTiles(logs)
                PerformanceGrid(columns: PerformanceTile.columns(tiles.count, narrow: narrow)) {
                    ForEach(Array(tiles.enumerated()), id: \.offset) { _, c in PerformanceTile(c: c).performanceFocus() }
                }
            }
            LazyVStack(spacing: 10) {
                ForEach(showsAll ? l.history : Array(l.history.prefix(12)), id: \.id) { r in
                    PerformanceHistoryRow(r: r, film: r.playback?.titleId.flatMap { l.titles[$0] }, chosen: r.id == l.shown?.id) { l.selected = r.id }
                }
            }
            HStack(spacing: Self.gap) {
                if l.history.count > 12, !showsAll { button("Show All \(l.history.count)", "performance_all", "chevron.down") { showsAll = true } }
                button("Delete All …", "performance_delete", "trash") { asksDelete = true }
            }
            .performanceFocusSection()
        }
    }

    static func symbol(_ a: PerformanceFinding.Area) -> String {
        switch a {
        case .disk: "internaldrive"
        case .server: "server.rack"
        case .network: "network"
        case .player: "appletv"
        case .screen: "tv"
        default: "info.circle"
        }
    }
}

/// Dark stage of the performance pages: glow, margins and a type size that follows the setting of the system
struct PerformanceStage<Content: View>: View {
    let tone: ReportDocument.Tone?
    @ViewBuilder let content: (_ narrow: Bool) -> Content
    @State private var width: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = Self.base

    static var base: CGFloat {
        #if os(tvOS)
        1
        #elseif os(macOS)
        0.56
        #else
        0.62
        #endif
    }

    var body: some View {
        var theme = PerformanceTheme.dark
        theme.scale = Self.base == 1 ? 1 : unit
        let narrow = width < 560
        return ScrollView {
            VStack(alignment: .leading, spacing: 26 * theme.scale) { content(narrow) }
                .padding(.horizontal, Self.base == 1 ? 40 : narrow ? 18 : 32)
                .padding(.top, 10).padding(.bottom, 60)
                .frame(maxWidth: Self.base == 1 ? 1640 : 1000)
                .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background { PerformanceGlow(tone: tone).background(theme.background).ignoresSafeArea() }
        .environment(\.performanceTheme, theme)
        .environment(\.colorScheme, .dark)
        #if os(iOS)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(theme.background, for: .navigationBar)
        #endif
    }
}

struct PerformanceNote: View {
    let text: LocalizedStringKey
    @Environment(\.performanceTheme) private var t
    var body: some View { Text(text).font(t.font(22)).foregroundStyle(t.dim).fixedSize(horizontal: false, vertical: true) }
}

private struct PerformanceIntro: View {
    @Environment(\.performanceTheme) private var t
    var body: some View {
        VStack(alignment: .leading, spacing: 16 * t.scale) {
            Text("How fast is your cinema at home?").font(t.font(64, .heavy)).foregroundStyle(t.text)
            Text("Every film travels from the disk to the screen. The check measures each part of the way on its own and names the one that slows it down.")
                .font(t.font(28)).foregroundStyle(t.text.opacity(0.85))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PerformanceRunning: View {
    let p: PerformanceCheck.Progress
    let live: [Double]
    let narrow: Bool
    @Environment(\.performanceTheme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let steps = PerformanceCheck.Step.allCases, at = steps.firstIndex(of: p.step) ?? 0
        VStack(alignment: .leading, spacing: 24 * t.scale) {
            HStack(spacing: 8 * t.scale) {
                ForEach(0..<steps.count, id: \.self) { i in Capsule().fill(i < at ? t.good : i == at ? t.first : t.line).frame(height: 8 * t.scale) }
            }
            .animation(calm ? nil : .easeInOut, value: at)
            Text(PerformanceText.step(p.step)).font(t.font(40, .bold)).foregroundStyle(t.text)
            ZStack(alignment: .topLeading) {
                PerformanceLiveCurve(values: live).padding(.top, 170 * t.scale)
                if let m = p.mbit {
                    HStack(alignment: .firstTextBaseline, spacing: 14 * t.scale) {
                        Text(PerformanceText.number(m)).font(t.font(140, .heavy)).foregroundStyle(t.text).contentTransition(.numericText(value: m))
                            .lineLimit(1).minimumScaleFactor(0.5)
                        Text(verbatim: "Mbit/s").font(t.font(40, .semibold)).foregroundStyle(t.dim)
                    }
                    .shadow(color: t.background, radius: 14)
                    .animation(calm ? nil : .easeOut(duration: 0.4), value: m)
                } else {
                    ProgressView().controlSize(.large).padding(.top, 40 * t.scale)
                }
            }
            .frame(height: (narrow ? 330 : 380) * t.scale)
        }
        .accessibilityElement(children: .combine)
        .identifier("performance_state")
        PerformanceChain(nodes: PerformanceNode.all(nil, nil), active: PerformanceNode.active(p.step), narrow: narrow).padding(.vertical, 20 * t.scale)
    }
}

struct PerformanceRows: View {
    let title: String
    let rows: [ReportDocument.Row]
    @Environment(\.performanceTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 12 * t.scale) {
            Text(title).font(t.font(26, .bold)).foregroundStyle(t.text)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack(alignment: .firstTextBaseline) {
                    Text(r.label).foregroundStyle(t.dim)
                    Spacer(minLength: 12)
                    Text(r.value).foregroundStyle(t.text).monospacedDigit().multilineTextAlignment(.trailing)
                }
                .font(t.font(23))
            }
        }
        .performanceCard()
    }
}

/// A check opens its result above; a playback with stalls unfolds them
private struct PerformanceHistoryRow: View {
    let r: PerformanceReport
    let film: String?
    let chosen: Bool
    let choose: () -> Void
    @State private var unfolded = false
    @Environment(\.performanceTheme) private var t

    var body: some View {
        let stalls = r.playback?.stalls ?? []
        let bad = r.result?.bottleneck != nil || !stalls.isEmpty || (r.playback?.startMs ?? 0) >= PlaybackRecorder.slowStartMs
        Button { if r.check != nil { choose() } else { unfolded.toggle() } } label: {
            HStack(alignment: .top, spacing: 20 * t.scale) {
                Image(systemName: r.check != nil ? "gauge.with.dots.needle.67percent" : "play.fill").foregroundStyle(t.dim).frame(width: 40 * t.scale)
                VStack(alignment: .leading, spacing: 4 * t.scale) {
                    Text(film ?? PerformanceText.report(r)).font(t.font(25, .semibold)).foregroundStyle(t.text)
                    Text([film == nil ? nil : PerformanceText.report(r), PerformanceText.date(r.playback?.startedAt ?? r.createdAt), r.deviceName, r.check?.film.map { "\(PerformanceText.number($0.averageMbit)) Mbit/s" }, r.playback.map { PerformanceText.duration($0.seconds) }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(t.font(21)).foregroundStyle(t.dim)
                    if unfolded {
                        ForEach(Array(stalls.enumerated()), id: \.offset) { _, s in
                            Text("At \(TimeFormat.text(s.position)): stood still for \(PerformanceText.number(s.seconds)) seconds. \(PerformanceText.cause(s.cause))")
                                .font(t.font(21)).foregroundStyle(t.text.opacity(0.85))
                        }
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if chosen { Image(systemName: "eye.fill").foregroundStyle(t.dim).accessibilityLabel("Shown above") }
                Image(systemName: bad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(bad ? t.warning : t.good)
                    .accessibilityLabel(bad ? Text("Problem") : Text("OK"))
            }
            .font(t.font(26))
            .performanceCard()
        }
        .buttonStyle(PerformancePlainButton())
        .identifier("performance_report:\(r.id ?? "")")
    }
}

/// tvOS puts a white plate behind plain buttons; here the card itself lights up
struct PerformancePlainButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct PerformanceGrid<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: Content
    @Environment(\.performanceTheme) private var t

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18 * t.scale, alignment: .top), count: columns), spacing: 18 * t.scale) { content }
    }
}

#if os(tvOS)
private struct PerformanceFocusable: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View { content.environment(\.performanceFocused, focused).focusable().focused($focused) }
}
#endif

extension View {
    /// tvOS scrolls only to what can have the focus
    @ViewBuilder func performanceFocus() -> some View {
        #if os(tvOS)
        modifier(PerformanceFocusable())
        #else
        self
        #endif
    }

    /// tvOS lets the title float over the scrolled cards; there the page's own headline does its work
    @ViewBuilder func performanceTitle(_ t: LocalizedStringKey) -> some View {
        #if os(tvOS)
        toolbar(.hidden, for: .navigationBar)
        #else
        navigationTitle(t)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        #endif
    }

    /// Down from any card reaches the button, wherever it stands in the row
    @ViewBuilder func performanceFocusSection() -> some View {
        #if os(tvOS)
        frame(maxWidth: .infinity, alignment: .leading).focusSection()
        #else
        self
        #endif
    }
}
