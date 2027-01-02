import Charts
import CineviaControl
import CineviaProtocol
import SwiftUI

// Building blocks of the performance page. The same ones are printed into the PDF and the picture of the export, hence colors
// and sizes come from the theme: dark on the screen and in the picture, light on paper.

struct PerformanceTheme: Equatable {
    var background, card, raised, text, dim, line, good, warning, first, second: Color
    /// 1 = points on the TV
    var scale: CGFloat
    var still = false

    static func hex(_ x: Int) -> Color { Color(red: Double(x >> 16 & 255) / 255, green: Double(x >> 8 & 255) / 255, blue: Double(x & 255) / 255) }
    static let dark = PerformanceTheme(background: Palette.reason, card: hex(0x16181C), raised: hex(0x2A2E36), text: Palette.text, dim: hex(0xA9ABB2), line: hex(0x2B2E35),
                                       good: hex(0x4CD964), warning: hex(0xFFB340), first: hex(0x338CED), second: hex(0xE76624), scale: 1)
    static let paper = PerformanceTheme(background: .white, card: hex(0xF4F5F7), raised: hex(0xF4F5F7), text: hex(0x0B0C0E), dim: hex(0x5C5F66), line: hex(0xDCDEE3),
                                        good: hex(0x1B7A34), warning: hex(0xA84300), first: hex(0x257DE0), second: hex(0xC9500F), scale: 0.4, still: true)

    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size * scale, weight: weight) }
    func color(_ t: ReportDocument.Tone) -> Color {
        switch t {
        case .good: good
        case .warning: warning
        case .neutral: dim
        }
    }
}

extension EnvironmentValues {
    @Entry var performanceTheme = PerformanceTheme.dark
    /// The card has the focus of the remote (tvOS)
    @Entry var performanceFocused = false
}

// MARK: - The way of a film

/// One station between disk and screen
struct PerformanceNode: Identifiable, Equatable {
    enum Place: String { case disk, server, network, player, screen }
    var place: Place
    var name: String, symbol: String, value: String?, tone: ReportDocument.Tone
    var id: String { place.rawValue }

    static func all(_ m: PerformanceMeasurement?, _ r: PerformanceResult?) -> [PerformanceNode] {
        let findings = ([r?.bottleneck].compactMap { $0 } + (r?.findings ?? []))
        func tone(_ p: Place, _ measured: Bool) -> ReportDocument.Tone {
            findings.contains { $0.area.rawValue == p.rawValue } ? .warning : measured ? .good : .neutral
        }
        func mbit(_ x: Double?) -> String? { x.map { "\(PerformanceText.number($0)) Mbit/s" } }
        let s = m?.machine, wifi = m?.player.link == .wifi
        let disk = m?.disks.compactMap(\.sequentialMbit).min()
        var n = [
            PerformanceNode(place: .disk, name: String(localized: "Disk"), symbol: "internaldrive.fill", value: mbit(disk), tone: tone(.disk, disk != nil)),
            PerformanceNode(place: .server, name: String(localized: "Server"), symbol: "server.rack",
                            value: s?.temperatureCelsius.map { "\(PerformanceText.number($0)) °C" } ?? s?.ownCPUPercent.map { "\(PerformanceText.number($0)) %" }, tone: tone(.server, s != nil)),
            PerformanceNode(place: .network, name: wifi ? "Wi-Fi" : String(localized: "Network"), symbol: wifi ? "wifi" : "cable.connector",
                            value: mbit(m?.network?.averageMbit), tone: tone(.network, m?.network != nil)),
            PerformanceNode(place: .player, name: m?.player.model.map(PerformanceText.device) ?? PerformanceText.device(DeviceModel.model),
                            symbol: PerformanceText.deviceSymbol(m?.player.model ?? DeviceModel.model), value: mbit(m?.film?.averageMbit), tone: tone(.player, m?.film != nil)),
        ]
        let model = m?.player.model ?? DeviceModel.model
        if model.hasPrefix("AppleTV") || PerformanceText.isTV {
            let p = m?.player
            n.append(PerformanceNode(place: .screen, name: String(localized: "TV", comment: "The television set"), symbol: "tv.fill",
                                     value: p?.audioOutput == nil ? nil : p?.hdr == true ? "HDR" : "SDR",
                                     tone: tone(.screen, p?.matchesFrameRate == true)))
        }
        return n
    }

    /// The part of the way that is being measured
    static func active(_ s: PerformanceCheck.Step) -> Set<Place> {
        switch s {
        case .server: [.server]
        case .response: [.server, .network, .player]
        case .disks: [.disk, .server]
        case .network: [.server, .network, .player]
        case .film: [.disk, .server, .network, .player]
        case .evaluation: []
        }
    }
}

struct PerformanceChain: View {
    let nodes: [PerformanceNode]
    var active: Set<PerformanceNode.Place>?
    var narrow = false
    @Environment(\.performanceTheme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let size = (narrow ? 92 : 132) * t.scale
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(nodes.enumerated()), id: \.element.id) { i, n in
                if i > 0 {
                    let on = active?.contains(n.place) == true && active?.contains(nodes[i - 1].place) == true
                    PerformanceFlow(moving: on && !calm && !t.still, lit: active == nil ? n.tone == .good : on)
                        .frame(height: size).frame(maxWidth: .infinity)
                }
                node(n, size)
            }
        }
    }

    private func node(_ n: PerformanceNode, _ size: CGFloat) -> some View {
        let lit = active == nil || active!.contains(n.place)
        // While it runs the last result does not count any more
        let color = active == nil ? t.color(n.tone) : lit ? t.first : t.dim
        return VStack(spacing: 10 * t.scale) {
            ZStack {
                Circle().fill(color.opacity(lit ? 0.16 : 0.06))
                Circle().strokeBorder(color.opacity(lit ? 1 : 0.35), lineWidth: max(1, 4 * t.scale))
                Image(systemName: n.symbol).font(.system(size: size * 0.36, weight: .medium)).foregroundStyle(lit ? t.text : t.dim)
                    .symbolEffect(.pulse, isActive: active != nil && lit && !calm && !t.still)
                if active == nil, n.tone != .neutral {
                    Image(systemName: n.tone == .good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: size * 0.26)).foregroundStyle(t.background, color)
                        .symbolRenderingMode(.palette)
                        .offset(x: size * 0.36, y: size * 0.36)
                }
            }
            .frame(width: size, height: size)
            .shadow(color: t.still ? .clear : color.opacity(active != nil && lit ? 0.55 : 0), radius: 24 * t.scale)
            Text(n.name).font(t.font(narrow ? 21 : 25, .semibold)).foregroundStyle(t.text)
            Text(active == nil ? n.value ?? " " : " ").font(t.font(narrow ? 18 : 22)).monospacedDigit().foregroundStyle(t.dim)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .frame(width: size * (narrow ? 1.2 : 1.45))
        .animation(calm ? nil : .easeInOut(duration: 0.4), value: active)
        .accessibilityElement(children: .combine)
    }
}

/// Line between two stations; while data flows, dots of light run along it
private struct PerformanceFlow: View {
    let moving: Bool, lit: Bool
    @Environment(\.performanceTheme) private var t

    var body: some View {
        let color = moving ? t.first : lit ? t.good : t.dim
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { c in
            Canvas { g, s in
                let y = s.height / 2, w = max(1, 4 * t.scale)
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: s.width, y: y))
                g.stroke(p, with: .color(color.opacity(moving ? 0.35 : 0.5)), style: StrokeStyle(lineWidth: w, lineCap: .round))
                guard moving else { return }
                let time = c.date.timeIntervalSinceReferenceDate
                let dots = max(1, min(4, Int(s.width / (38 * t.scale))))
                for i in 0..<dots {
                    let f = (time * 0.8 + Double(i) / Double(dots)).truncatingRemainder(dividingBy: 1), x = f * s.width, r = 6 * t.scale
                    let fade = min(1, min(f, 1 - f) * 6)
                    g.fill(Path(ellipseIn: CGRect(x: x - r * 2.2, y: y - r * 2.2, width: r * 4.4, height: r * 4.4)), with: .color(t.first.opacity(0.25 * fade)))
                    g.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(t.text.opacity(fade)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Verdict

struct PerformanceVerdict: View {
    let card: ReportDocument.Card
    let subtitle: String
    @Environment(\.performanceTheme) private var t

    var body: some View {
        let color = t.color(card.tone)
        VStack(alignment: .leading, spacing: 14 * t.scale) {
            HStack(alignment: .firstTextBaseline, spacing: 22 * t.scale) {
                Image(systemName: card.tone == .good ? "checkmark.seal.fill" : card.tone == .warning ? "exclamationmark.triangle.fill" : "questionmark.circle.fill")
                    .foregroundStyle(color)
                Text(card.title).foregroundStyle(t.text).fixedSize(horizontal: false, vertical: true)
            }
            .font(t.font(60, .heavy))
            if let v = card.value { Text(v).font(t.font(30, .semibold)).foregroundStyle(t.text) }
            if let x = card.text { Text(x).font(t.font(28)).foregroundStyle(t.text.opacity(0.85)).fixedSize(horizontal: false, vertical: true) }
            Text(subtitle).font(t.font(22)).foregroundStyle(t.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Cards

struct PerformanceMeterCard: View {
    let m: ReportDocument.Meter
    @Environment(\.performanceTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 14 * t.scale) {
            Text(m.name).font(t.font(34, .heavy)).foregroundStyle(t.text)
            HStack(spacing: 12 * t.scale) {
                Image(systemName: m.tone == .good ? "checkmark.circle.fill" : m.tone == .warning ? "exclamationmark.triangle.fill" : "questionmark.circle").foregroundStyle(t.color(m.tone))
                Text(m.text).foregroundStyle(t.text)
            }
            .font(t.font(26, .semibold))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(t.line)
                    if let s = m.share { Capsule().fill(t.color(m.tone)).frame(width: max(g.size.height, g.size.width * min(1, s))) }
                }
            }
            .frame(height: 14 * t.scale)
            Text(m.detail ?? " ").font(t.font(21)).foregroundStyle(t.dim).fixedSize(horizontal: false, vertical: true)
        }
        .performanceCard()
    }
}

struct PerformanceTile: View {
    /// Tiles per row, so that none stands alone in the last one
    static func columns(_ n: Int, narrow: Bool = false) -> Int { narrow ? 2 : n < 3 ? max(1, n) : n % 3 == 0 ? 3 : 4 }

    let c: ReportDocument.Card
    @Environment(\.performanceTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 6 * t.scale) {
            Text(c.title).font(t.font(22, .medium)).foregroundStyle(t.dim)
            Text(c.value ?? "–").font(t.font(40, .bold)).foregroundStyle(t.text).lineLimit(1).minimumScaleFactor(0.5)
            Text(c.text ?? " ").font(t.font(20)).foregroundStyle(t.dim).lineLimit(2, reservesSpace: false)
        }
        .performanceCard()
    }
}

struct PerformanceFindingCard: View {
    let c: ReportDocument.Card
    var symbol = "exclamationmark.triangle.fill"
    @Environment(\.performanceTheme) private var t

    var body: some View {
        HStack(alignment: .top, spacing: 20 * t.scale) {
            Image(systemName: symbol).font(t.font(32)).foregroundStyle(t.color(c.tone)).frame(width: 48 * t.scale)
            VStack(alignment: .leading, spacing: 6 * t.scale) {
                Text(c.title).font(t.font(28, .bold)).foregroundStyle(t.text)
                if let v = c.value { Text(v).font(t.font(23)).monospacedDigit().foregroundStyle(t.dim) }
                if let x = c.text { Text(x).font(t.font(24)).foregroundStyle(t.text.opacity(0.85)) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .performanceCard()
    }
}

struct PerformanceHeading: View {
    let text: String
    @Environment(\.performanceTheme) private var t
    var body: some View {
        Text(text).font(t.font(32, .bold)).foregroundStyle(t.text).accessibilityAddTraits(.isHeader).frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func performanceCard() -> some View { modifier(PerformanceCardStyle()) }
}

private struct PerformanceCardStyle: ViewModifier {
    @Environment(\.performanceTheme) private var t
    @Environment(\.performanceFocused) private var card
    @Environment(\.isFocused) private var button

    func body(content: Content) -> some View {
        #if os(tvOS)
        let focused = card || button
        #else
        let focused = false
        #endif
        content
            .padding(28 * t.scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 24 * t.scale, style: .continuous).fill(focused ? t.raised : t.card))
            .overlay(RoundedRectangle(cornerRadius: 24 * t.scale, style: .continuous).strokeBorder(t.text.opacity(focused ? 0.9 : 0), lineWidth: 4 * t.scale))
            .scaleEffect(focused ? 1.015 : 1)
            .animation(.easeOut(duration: 0.15), value: focused)
            .accessibilityElement(children: .combine)
    }
}

// MARK: - Curves

struct PerformanceChart: View {
    let c: ReportDocument.Chart
    @Environment(\.performanceTheme) private var t

    private struct Point: Identifiable { let id: String, series: String, x: Int, y: Double }

    var body: some View {
        let points = c.series.flatMap { s in s.points.enumerated().map { Point(id: "\(s.name)\($0)", series: s.name, x: $0 + 1, y: $1) } }
        VStack(alignment: .leading, spacing: 14 * t.scale) {
            legend
            Chart {
                if let l = c.limit {
                    RuleMark(y: .value(c.limitName ?? "", l)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4])).foregroundStyle(t.dim)
                }
                ForEach(points) {
                    LineMark(x: .value(c.xUnit, $0.x), y: .value(c.unit, $0.y), series: .value(c.unit, $0.series))
                        .lineStyle(StrokeStyle(lineWidth: max(1.5, 4 * t.scale), lineCap: .round, lineJoin: .round))
                        .foregroundStyle($0.series == c.series.first?.name ? t.first : t.second)
                }
            }
            .chartYScale(domain: 0...c.top)
            .chartXScale(domain: 1...max(2, c.series.map(\.points.count).max() ?? 2))
            .chartLegend(.hidden)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(t.line)
                AxisValueLabel { if let d = v.as(Double.self) { Text(PerformanceText.number(d)).font(t.font(19)).foregroundStyle(t.dim) } }
            } }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { v in
                AxisValueLabel { if let i = v.as(Int.self) { Text("\(i)").font(t.font(19)).foregroundStyle(t.dim) } }
            } }
            .frame(height: 300 * t.scale)
        }
        .performanceCard()
    }

    private var legend: some View {
        // Several lines on a phone
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 30 * t.scale) { keys }.fixedSize()
            VStack(alignment: .leading, spacing: 6 * t.scale) { keys }
        }
        .font(t.font(21)).foregroundStyle(t.dim)
    }

    @ViewBuilder private var keys: some View {
        ForEach(Array(c.series.enumerated()), id: \.offset) { i, s in
            HStack(spacing: 10 * t.scale) {
                Capsule().fill(i == 0 ? t.first : t.second).frame(width: 28 * t.scale, height: 6 * t.scale)
                Text(s.name)
            }
        }
        if let l = c.limit {
            HStack(spacing: 10 * t.scale) {
                HStack(spacing: 4 * t.scale) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(t.dim).frame(width: 7 * t.scale, height: max(1, 3 * t.scale)) } }
                Text(verbatim: "\(c.limitName ?? ""): \(PerformanceText.number(l)) \(c.unit)")
            }
        }
        Text(verbatim: "\(c.unit) · \(c.xUnit)")
    }
}

/// The speed while it is being measured: only the line, no axes
struct PerformanceLiveCurve: View {
    let values: [Double]
    /// Readings that fill the whole width
    var width = 24
    @Environment(\.performanceTheme) private var t

    var body: some View {
        Canvas { g, s in
            guard values.count > 1 else { return }
            let top = ReportDocument.Chart.nice(values.max() ?? 1) * 1.05, step = s.width / CGFloat(max(width, values.count) - 1)
            func at(_ i: Int) -> CGPoint { CGPoint(x: CGFloat(i) * step, y: s.height * (1 - values[i] / top)) }
            var line = Path()
            line.move(to: at(0))
            for i in 1..<values.count { line.addLine(to: at(i)) }
            var area = line
            area.addLine(to: CGPoint(x: at(values.count - 1).x, y: s.height))
            area.addLine(to: CGPoint(x: 0, y: s.height))
            area.closeSubpath()
            g.fill(area, with: .linearGradient(Gradient(colors: [t.first.opacity(0.35), t.first.opacity(0)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: s.height)))
            g.stroke(line, with: .color(t.first), style: StrokeStyle(lineWidth: max(2, 5 * t.scale), lineCap: .round, lineJoin: .round))
            let e = at(values.count - 1), r = 8 * t.scale
            g.fill(Path(ellipseIn: CGRect(x: e.x - r, y: e.y - r, width: 2 * r, height: 2 * r)), with: .color(t.text))
        }
        .accessibilityHidden(true)
    }
}
