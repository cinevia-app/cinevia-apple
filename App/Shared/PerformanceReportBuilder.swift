import CineviaControl
import CineviaProtocol
import Foundation
import SwiftUI

// What the page and every export say, built in one place from the stored reports.

extension PerformanceText {
    static var isTV: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    static func device(_ model: String) -> String {
        model.hasPrefix("AppleTV") ? "Apple TV" : model.hasPrefix("iPhone") ? "iPhone" : model.hasPrefix("iPad") ? "iPad" : model.contains("Mac") ? "Mac" : String(localized: "This Device")
    }

    /// Models nobody knows, as in the simulator
    private static var ownSymbol: String {
        #if os(tvOS)
        "appletv.fill"
        #elseif os(macOS)
        "macbook"
        #else
        "iphone"
        #endif
    }

    static func deviceSymbol(_ model: String) -> String {
        model.hasPrefix("AppleTV") ? "appletv.fill" : model.hasPrefix("iPhone") ? "iphone" : model.hasPrefix("iPad") ? "ipad" : model.contains("Mac") ? "macbook" : ownSymbol
    }

    static func duration(_ seconds: Double) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds < 60 ? [.seconds] : [.hours, .minutes]
        return Duration.seconds(seconds).formatted(.units(allowed: units, width: .abbreviated))
    }
}

@MainActor
enum PerformanceReportBuilder {
    typealias Doc = ReportDocument
    private static func n(_ x: Double?) -> String { PerformanceText.number(x) }
    private static func mbit(_ x: Double?) -> String? { x.map { "\(n($0)) Mbit/s" } }

    static func verdict(_ r: PerformanceResult) -> Doc.Card {
        if let b = r.bottleneck { return card(b) }
        return r.incomplete ? .init(String(localized: "No bottleneck found so far"), text: String(localized: "Not everything could be measured."))
            : .init(String(localized: "Everything is fast enough"), text: String(localized: "Nothing between disk and screen slows down your films."), tone: .good)
    }

    static func card(_ f: PerformanceFinding) -> Doc.Card {
        .init(PerformanceText.title(f), value: PerformanceText.measured(f), text: PerformanceText.advice(f), tone: .warning)
    }

    static func meters(_ m: PerformanceMeasurement, _ r: PerformanceResult) -> [Doc.Meter] {
        let speed = [m.film?.averageMbit, m.network?.averageMbit].compactMap { $0 }.min()
        return r.playable.map { p in
            let g = PerformanceText.grade(p.grade), d = m.demands.first { $0.kind == p.kind }
            let share = speed.flatMap { s in s > 0 ? d.map { $0.peakMbit / s } : nil }
            return .init(PerformanceText.kind(p.kind), text: g.text,
                         detail: share.map { String(localized: "needs at most \(n(max(1, $0 * 100))) % of your speed") },
                         share: share, tone: p.grade == .good ? .good : p.grade == .tight || p.grade == .poor ? .warning : .neutral)
        }
    }

    static func tiles(_ m: PerformanceMeasurement) -> [Doc.Card] {
        var c: [Doc.Card] = []
        if let t = m.network { c.append(.init(String(localized: "Network"), value: mbit(t.averageMbit), text: String(localized: "slowest second \(n(t.worstSecondMbit))"))) }
        if let t = m.film { c.append(.init(String(localized: "Film from the Disk"), value: mbit(t.averageMbit), text: String(localized: "slowest second \(n(t.worstSecondMbit))"))) }
        if let d = m.disks.filter({ $0.sequentialMbit != nil }).min(by: { $0.sequentialMbit! < $1.sequentialMbit! }) {
            c.append(.init(m.disks.count > 1 ? String(localized: "Slowest Disk") : String(localized: "Disk"), value: mbit(d.sequentialMbit), text: d.name))
        }
        if let x = m.network?.idleMs { c.append(.init(String(localized: "Response Time"), value: "\(n(x)) ms", text: m.network?.loadedMs.map { String(localized: "under load \(n($0)) ms") })) }
        if let s = m.machine {
            if let x = s.temperatureCelsius { c.append(.init(String(localized: "Server Temperature"), value: "\(n(x)) °C", text: s.model)) }
            if let o = s.ownCPUPercent, let f = s.foreignCPUPercent {
                c.append(.init(String(localized: "Server Load"), value: "\(n(min(100, o + f))) %", text: String(localized: "\(n(o)) % Cinevia, \(n(f)) % others")))
            }
        }
        return c
    }

    /// Curve of both transfers; nil for reports from before the seconds were kept
    static func curve(_ m: PerformanceMeasurement) -> Doc.Chart? {
        let s = [(String(localized: "Network"), m.network), (String(localized: "Film from the Disk"), m.film)]
            .compactMap { name, t in t?.perSecondMbit.flatMap { $0.count > 1 ? Doc.Series(name, $0) : nil } }
        guard !s.isEmpty else { return nil }
        let owned = m.demands.filter { $0.films > 0 }, top = (owned.isEmpty ? m.demands : owned).max { $0.peakMbit < $1.peakMbit }
        return .init(unit: "Mbit/s", xUnit: String(localized: "seconds"), series: s,
                     limitName: top.map { String(localized: "\(PerformanceText.kind($0.kind)) needs at most") }, limit: top?.peakMbit)
    }

    /// Speeds of the last checks of the device whose check is on the screen, oldest first
    static func trend(_ reports: [PerformanceReport], like r: PerformanceReport?) -> Doc.Chart? {
        let device = r?.deviceName ?? reports.first { $0.check?.player.model == r?.check?.player.model }?.deviceName
        let all = reports.filter { $0.deviceName == device }.compactMap(\.check).filter { $0.network != nil && $0.film != nil }.prefix(30).reversed()
        guard all.count > 1 else { return nil }
        return .init(unit: "Mbit/s", xUnit: String(localized: "last \(all.count) checks"), series: [
            .init(String(localized: "Network"), all.map { $0.network!.averageMbit }), .init(String(localized: "Film from the Disk"), all.map { $0.film!.averageMbit })])
    }

    static func playbackTiles(_ logs: [PlaybackLog]) -> [Doc.Card] {
        guard !logs.isEmpty else { return [] }
        let stalled = logs.filter { !$0.stalls.isEmpty || $0.moreStalls > 0 }
        let starts = logs.compactMap(\.startMs).sorted(), causes = Dictionary(grouping: logs.flatMap(\.stalls), by: \.cause)
        var c: [Doc.Card] = [
            .init(String(localized: "Films Played"), value: "\(logs.count)", text: PerformanceText.duration(logs.reduce(0) { $0 + $1.seconds })),
            .init(String(localized: "Without a Stall"), value: "\(n((Double(logs.count - stalled.count) / Double(logs.count) * 100).rounded(.down))) %",
                  text: String(localized: "\(logs.reduce(0) { $0 + $1.stalls.count + $1.moreStalls }) stalls")),
        ]
        if !starts.isEmpty { c.append(.init(String(localized: "Start of a Film"), value: "\(n(starts[starts.count / 2] / 1000)) s", text: String(localized: "typical time until the picture"))) }
        if let x = causes.max(by: { $0.value.count < $1.value.count }) { c.append(.init(String(localized: "Most Frequent Cause"), value: "\(x.value.count)×", text: PerformanceText.cause(x.key))) }
        return c
    }

    /// All numbers of a check, as groups with a heading
    static func details(_ m: PerformanceMeasurement) -> [(title: String, rows: [Doc.Row])] {
        var out: [(title: String, rows: [Doc.Row])] = []
        func group(_ title: String, _ r: [(String, String?)]) {
            let rows = r.compactMap { l, v in v.map { Doc.Row(l, $0) } }
            if !rows.isEmpty { out.append((title, rows)) }
        }
        func ms(_ x: Double?) -> String? { x.map { "\(n($0)) ms" } }
        for (title, t) in [(String(localized: "Network"), m.network), (String(localized: "Film from the Disk"), m.film)] {
            guard let t else { continue }
            group(title, [(String(localized: "Average"), mbit(t.averageMbit)), (String(localized: "Slowest Second"), mbit(t.worstSecondMbit)),
                          (String(localized: "Response Time"), ms(t.idleMs)), (String(localized: "Response Time Under Load"), ms(t.loadedMs))])
        }
        for d in m.disks {
            let i = m.machine?.disks.first { $0.sourceId == d.sourceId }
            group(String(localized: "Disk: \(d.name)"), [
                (String(localized: "Speed"), mbit(d.sequentialMbit) ?? (d.failure == nil ? nil : String(localized: "not measured"))),
                (String(localized: "Slowest Place"), mbit(d.slowestMbit)), (String(localized: "Access Time"), ms(d.seekMs)), ("RAID", i?.raid),
                ("USB", i?.usbMbit.map { "\($0) Mbit/s" }), (String(localized: "Free"), i?.freeBytes?.formatted(.byteCount(style: .file)))])
        }
        if let s = m.machine {
            group("Server", [
                (String(localized: "Model"), s.model), (String(localized: "Network Port"), s.network.map { x in x.speedMbit.map { "\(x.name), \($0) Mbit/s" } ?? x.name }),
                (String(localized: "Processor"), s.ownCPUPercent.flatMap { o in s.foreignCPUPercent.map { String(localized: "\(n(o)) % Cinevia, \(n($0)) % others") } }),
                (String(localized: "Temperature"), s.temperatureCelsius.map { "\(n($0)) °C" }),
                (String(localized: "Free Memory"), s.memoryAvailable.flatMap { a in s.memoryTotal.map {
                    String(localized: "\(a.formatted(.byteCount(style: .memory))) of \($0.formatted(.byteCount(style: .memory)))") } })])
        }
        let p = m.player
        group(p.model.map(PerformanceText.device) ?? String(localized: "This Device"), [
            (String(localized: "Model"), p.model), (String(localized: "System"), p.system), (String(localized: "Connection"), p.link.map(link)),
            (String(localized: "Sound Output"), p.audioOutput.map { x in p.audioChannels.map { String(localized: "\(x), \($0) channels") } ?? x }),
            ("HDR", p.hdr.map(yes)), (String(localized: "Follows the Frame Rate"), p.matchesFrameRate.map(yes))])
        group(String(localized: "What the Films Need"), m.demands.map { d in
            (PerformanceText.kind(d.kind), String(localized: "\(n(d.averageMbit)) Mbit/s, at times \(n(d.peakMbit))")) })
        return out
    }

    private static func yes(_ x: Bool) -> String { x ? String(localized: "yes") : String(localized: "no") }

    static func link(_ l: PlayerStatus.Link) -> String {
        switch l {
        case .wired: String(localized: "Cable")
        case .wifi: "Wi-Fi"
        case .cellular: String(localized: "Cellular")
        default: String(localized: "Other")
        }
    }

    static func subtitle(_ r: PerformanceReport) -> String {
        [r.deviceName ?? r.check?.player.model.map(PerformanceText.device), PerformanceText.date(r.createdAt)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// `check` in full, then the history of whatever else `reports` holds
    static func document(check r: PerformanceReport?, reports: [PerformanceReport], titles: [String: String]) -> Doc {
        var s: [Doc.Section] = []
        let logs = reports.filter { $0.playback != nil }, checks = reports.filter { $0.check != nil && $0.result != nil }
        if let m = r?.check, let x = r?.result {
            if !x.findings.isEmpty { s.append(.init(String(localized: "Also Worth Knowing"), .cards(x.findings.map(card)))) }
            s.append(.init(String(localized: "What Plays on This Device"), .meters(meters(m, x))))
            if let c = curve(m) { s.append(.init(String(localized: "Speed Second by Second"), .chart(c))) }
            s.append(.init(String(localized: "Measured"), .cards(tiles(m))))
        }
        if checks.count > 1 {
            if let t = trend(checks, like: r) { s.append(.init(String(localized: "Development"), .chart(t))) }
            s.append(.init(String(localized: "All Checks"), .table(
                columns: [String(localized: "Date"), String(localized: "Device"), String(localized: "Result"), String(localized: "Network"), String(localized: "Film")],
                rows: checks.map { [PerformanceText.date($0.createdAt), $0.deviceName ?? "", $0.result?.bottleneck.map(PerformanceText.title) ?? String(localized: "no bottleneck"),
                                    mbit($0.check?.network?.averageMbit) ?? "–", mbit($0.check?.film?.averageMbit) ?? "–"] })))
        }
        if !logs.isEmpty {
            s.append(.init(String(localized: "Playback Log"), .cards(playbackTiles(logs.compactMap(\.playback)))))
            s.append(.init(String(localized: "All Playbacks"), .table(
                columns: [String(localized: "Date"), String(localized: "Device"), String(localized: "Film"), String(localized: "Played"), String(localized: "Stalls")],
                rows: logs.map { l in
                    let p = l.playback!, c = p.stalls.count + p.moreStalls
                    return [PerformanceText.date(p.startedAt), l.deviceName ?? "", p.titleId.flatMap { titles[$0] } ?? "–", PerformanceText.duration(p.seconds),
                            c == 0 ? "0" : "\(c) (\(PerformanceText.causes(p)))"]
                })))
        }
        if let m = r?.check { s += details(m).map { .init($0.title, .rows($0.rows)) } }
        let v = r?.result.map(verdict) ?? .init(logs.isEmpty ? String(localized: "\(checks.count) checks") : String(localized: "\(logs.count) films played"))
        return Doc(title: String(localized: "\(Product.name) Performance Report"), subtitle: r.map(subtitle) ?? PerformanceText.date(Date().formatted(.iso8601)), verdict: v, sections: s,
                   footer: String(localized: "Made with \(Product.name) \(Product.version) on \(Date().formatted(date: .long, time: .shortened)). Speeds in megabits per second."))
    }
}

// MARK: - PDF and picture

/// A section of the document on paper
private struct PaperSection: View {
    let block: ReportDocument.Block
    @Environment(\.performanceTheme) private var t

    var body: some View {
        switch block {
        case .cards(let c):
            if c.contains(where: { $0.tone == .warning }) {
                VStack(spacing: 14 * t.scale) { ForEach(Array(c.enumerated()), id: \.offset) { PerformanceFindingCard(c: $1) } }
            } else { grid(c.map { AnyView(PerformanceTile(c: $0)) }, PerformanceTile.columns(c.count)) }
        case .meters(let m): grid(m.map { AnyView(PerformanceMeterCard(m: $0)) }, 3)
        case .chart(let c): PerformanceChart(c: c)
        case .rows, .table: EmptyView()   // drawn row by row, they may cross pages
        }
    }

    private func grid(_ v: [AnyView], _ columns: Int) -> some View {
        Grid(horizontalSpacing: 14 * t.scale, verticalSpacing: 14 * t.scale) {
            ForEach(Array(stride(from: 0, to: v.count, by: columns)), id: \.self) { i in
                GridRow { ForEach(0..<columns, id: \.self) { k in if i + k < v.count { v[i + k] } else { Color.clear.gridCellUnsizedAxes(.vertical) } } }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PaperRow: View {
    let cells: [String]
    var head = false
    @Environment(\.performanceTheme) private var t

    var body: some View {
        VStack(spacing: 6 * t.scale) {
            HStack(alignment: .top, spacing: 12 * t.scale) {
                ForEach(Array(cells.enumerated()), id: \.offset) { i, c in
                    Text(c).font(t.font(21, head ? .semibold : .regular)).monospacedDigit().foregroundStyle(head || cells.count == 2 && i == 0 ? t.dim : t.text)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Rectangle().fill(t.line).frame(height: 0.5)
        }
        .padding(.vertical, 4 * t.scale)
    }
}

@MainActor
enum PerformancePaper {
    /// A4 with real text and lines, not a picture of them. A heading never stays alone at the foot of a page.
    static func pdf(_ d: ReportDocument, nodes: [PerformanceNode]) -> Data? {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842), side: CGFloat = 42, foot: CGFloat = 46, width = page.width - 2 * side
        let out = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: out), let g = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: d.title, kCGPDFContextCreator: Product.name] as CFDictionary) else { return nil }
        let theme = PerformanceTheme.paper
        func renderer(_ v: some View) -> ImageRenderer<AnyView> {
            let r = ImageRenderer(content: AnyView(v.frame(width: width).environment(\.performanceTheme, theme).environment(\.colorScheme, .light)))
            r.proposedSize = .init(width: width, height: nil)
            return r
        }
        func height(_ r: ImageRenderer<AnyView>) -> CGFloat { var h: CGFloat = 0; r.render { s, _ in h = s.height }; return h }
        func draw(_ r: ImageRenderer<AnyView>, _ top: CGFloat) {
            r.render { s, paint in
                g.saveGState()
                g.translateBy(x: side, y: page.height - top - s.height)
                paint(g)
                g.restoreGState()
            }
        }
        var y: CGFloat = 0, number = 0
        func newPage() {
            if number > 0 { g.endPDFPage() }
            number += 1
            g.beginPDFPage(nil)
            y = side
            draw(renderer(HStack { Text(d.footer); Spacer(); Text("Page \(number)") }.font(theme.font(17)).foregroundStyle(theme.dim)), page.height - foot + 12)
        }
        /// `keep`: this much more has to fit below it
        @discardableResult func put(_ v: some View, gap: CGFloat = 0, keep: CGFloat = 0) -> Bool {
            let r = renderer(v), h = height(r)
            var broke = false
            if y + gap + h + keep > page.height - foot, y > side { newPage(); broke = true }
            y += broke ? 0 : gap
            draw(r, y)
            y += h
            return broke
        }
        newPage()
        put(HStack { Text(d.title).font(theme.font(26, .bold)).foregroundStyle(theme.text); Spacer() })
        put(PerformanceVerdict(card: d.verdict, subtitle: d.subtitle), gap: 18)
        if !nodes.isEmpty { put(PerformanceChain(nodes: nodes), gap: 24) }
        for s in d.sections {
            let head = PerformanceHeading(text: s.title)
            switch s.block {
            case .rows(let r):
                put(head, gap: 20, keep: 40)
                for x in r { put(PaperRow(cells: [x.label, x.value])) }
            case .table(let c, let r):
                put(head, gap: 20, keep: 60)
                put(PaperRow(cells: c, head: true), gap: 4)
                for x in r where put(PaperRow(cells: x), keep: 0) { }
            default:
                let v = PaperSection(block: s.block)
                put(head, gap: 20, keep: min(500, height(renderer(v)) + 8))
                put(v, gap: 8)
            }
        }
        g.endPDFPage()
        g.closePDF()
        return out as Data
    }

    /// One picture with the most important things, to send to somebody
    static func picture(_ d: ReportDocument, nodes: [PerformanceNode]) -> Data? {
        var theme = PerformanceTheme.dark
        theme.scale = 0.75
        theme.still = true
        let shown = d.sections.filter { s in
            switch s.block {
            case .rows, .table: false
            default: true
            }
        }.prefix(5)
        let v = VStack(alignment: .leading, spacing: 30) {
            Text(d.title).font(theme.font(28, .bold)).foregroundStyle(theme.dim)
            PerformanceVerdict(card: d.verdict, subtitle: d.subtitle)
            if !nodes.isEmpty { PerformanceChain(nodes: nodes).padding(.vertical, 12) }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, s in
                VStack(alignment: .leading, spacing: 14) { PerformanceHeading(text: s.title); PaperSection(block: s.block) }
            }
            Text(d.footer).font(theme.font(19)).foregroundStyle(theme.dim)
        }
        .padding(56).frame(width: 1200)
        .background(PerformanceGlow(tone: d.verdict.tone).background(theme.background))
        .environment(\.performanceTheme, theme).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: v)
        r.scale = 1.5
        guard let i = r.cgImage else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, i, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

/// Soft light behind the verdict, in the color of the result
struct PerformanceGlow: View {
    let tone: ReportDocument.Tone?
    @Environment(\.performanceTheme) private var t
    var body: some View {
        GeometryReader { g in
            RadialGradient(colors: [(tone.map(t.color) ?? t.first).opacity(tone == .neutral ? 0.08 : 0.2), .clear], center: .topLeading, startRadius: 0, endRadius: max(g.size.width, 400) * 0.75)
        }
        .accessibilityHidden(true)
    }
}
