import Foundation

/// A report ready to be shown or exported. All texts are final (the app fills them in its language); the writers below only
/// give them a form. So PDF, image, web page and text always say the same.
public struct ReportDocument: Sendable, Equatable {
    public enum Tone: String, Sendable { case good, warning, neutral }

    public struct Card: Sendable, Equatable {
        public var title: String, value: String?, text: String?, tone: Tone
        public init(_ title: String, value: String? = nil, text: String? = nil, tone: Tone = .neutral) {
            self.title = title; self.value = value; self.text = text; self.tone = tone
        }
    }
    public struct Row: Sendable, Equatable {
        public var label: String, value: String
        public init(_ label: String, _ value: String) { self.label = label; self.value = value }
    }
    /// Which share of the measured speed something needs; nil = not measured
    public struct Meter: Sendable, Equatable {
        public var name: String, text: String, detail: String?, share: Double?, tone: Tone
        public init(_ name: String, text: String, detail: String? = nil, share: Double?, tone: Tone) {
            self.name = name; self.text = text; self.detail = detail; self.share = share; self.tone = tone
        }
    }
    public struct Series: Sendable, Equatable {
        public var name: String, points: [Double]
        public init(_ name: String, _ points: [Double]) { self.name = name; self.points = points }
    }
    public struct Chart: Sendable, Equatable {
        public var unit: String, xUnit: String, series: [Series], limitName: String?, limit: Double?
        public init(unit: String, xUnit: String, series: [Series], limitName: String? = nil, limit: Double? = nil) {
            self.unit = unit; self.xUnit = xUnit; self.series = series; self.limitName = limitName; self.limit = limit
        }
        public var top: Double { Self.nice(max(series.flatMap(\.points).max() ?? 0, limit ?? 0)) }

        /// The next round number for the end of an axis
        public static func nice(_ x: Double) -> Double {
            guard x > 0, x.isFinite else { return 1 }
            let p = pow(10, floor(log10(x)))
            return ([1, 1.5, 2, 3, 4, 5, 6, 8, 10].first { $0 * p >= x } ?? 10) * p
        }
    }
    public enum Block: Sendable, Equatable {
        case cards([Card])
        case rows([Row])
        case meters([Meter])
        case chart(Chart)
        case table(columns: [String], rows: [[String]])
    }
    public struct Section: Sendable, Equatable {
        public var title: String, block: Block
        public init(_ title: String, _ block: Block) { self.title = title; self.block = block }
    }

    public var title: String, subtitle: String, verdict: Card, sections: [Section], footer: String
    public init(title: String, subtitle: String, verdict: Card, sections: [Section], footer: String) {
        self.title = title; self.subtitle = subtitle; self.verdict = verdict; self.sections = sections; self.footer = footer
    }
}

// MARK: - Markdown

extension ReportDocument {
    public var markdown: String {
        func e(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
        func table(_ head: [String], _ rows: [[String]]) -> String {
            ([head, head.map { _ in "---" }] + rows).map { "| " + $0.map(e).joined(separator: " | ") + " |" }.joined(separator: "\n")
        }
        func line(_ c: Card) -> String {
            let head = "**\(c.title)**" + (c.value.map { " (\($0))" } ?? "")
            return head + (c.text.map { "  \n\($0)" } ?? "")
        }
        var parts = ["# \(title)", subtitle, line(verdict)]
        for s in sections {
            parts.append("## \(s.title)")
            switch s.block {
            case .cards(let c): parts.append(c.map { "- " + line($0).replacingOccurrences(of: "  \n", with: "  \n  ") }.joined(separator: "\n"))
            case .rows(let r): parts.append(table(["", ""], r.map { [$0.label, $0.value] }))
            case .meters(let m): parts.append(table(["", "", ""], m.map { [$0.name, $0.text, $0.detail ?? ""] }))
            case .table(let c, let r): parts.append(table(c, r))
            case .chart(let c):
                let n = c.series.map(\.points.count).max() ?? 0
                parts.append(table([c.xUnit] + c.series.map { "\($0.name) (\(c.unit))" },
                                   (0..<n).map { i in ["\(i + 1)"] + c.series.map { i < $0.points.count ? ReportTable.plain(($0.points[i] * 10).rounded() / 10) : "" } }))
                if let l = c.limit { parts.append("\(c.limitName ?? ""): \(ReportTable.plain((l * 10).rounded() / 10)) \(c.unit)") }
            }
        }
        return (parts + ["---", footer]).joined(separator: "\n\n") + "\n"
    }
}

// MARK: - Web page

extension ReportDocument {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// One file without anything from the internet: opens offline, prints on paper in light colors
    public func html(language: String) -> String {
        let e = Self.escape
        func card(_ c: Card, _ kind: String = "card") -> String {
            "<div class=\"\(kind) \(c.tone.rawValue)\"><h3>\(e(c.title))</h3>" + (c.value.map { "<p class=\"value\">\(e($0))</p>" } ?? "")
                + (c.text.map { "<p>\(e($0))</p>" } ?? "") + "</div>"
        }
        var body = "<header><p class=\"brand\">\(e(title))</p><p class=\"sub\">\(e(subtitle))</p></header>" + card(verdict, "verdict")
        for s in sections {
            body += "<section><h2>\(e(s.title))</h2>"
            switch s.block {
            case .cards(let c): body += "<div class=\"grid\">" + c.map { card($0) }.joined() + "</div>"
            case .rows(let r): body += "<table>" + r.map { "<tr><th scope=\"row\">\(e($0.label))</th><td>\(e($0.value))</td></tr>" }.joined() + "</table>"
            case .table(let c, let r):
                body += "<div class=\"wide\"><table class=\"list\"><thead><tr>" + c.map { "<th>\(e($0))</th>" }.joined() + "</tr></thead><tbody>"
                    + r.map { "<tr>" + $0.map { "<td>\(e($0))</td>" }.joined() + "</tr>" }.joined() + "</tbody></table></div>"
            case .meters(let m):
                body += m.map { x in
                    "<div class=\"meter \(x.tone.rawValue)\"><p><b>\(e(x.name))</b><span>\(e(x.text))</span></p>"
                        + (x.share.map { "<div class=\"track\"><i style=\"width:\(Int((min(1, max(0.01, $0)) * 100).rounded()))%\"></i></div>" } ?? "")
                        + (x.detail.map { "<p class=\"sub\">\(e($0))</p>" } ?? "") + "</div>"
                }.joined()
            case .chart(let c): body += Self.svg(c)
            }
            body += "</section>"
        }
        return """
        <!doctype html>
        <html lang="\(e(language))"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(e(title))</title><style>\(Self.style)</style></head>
        <body><main>\(body)<footer>\(e(footer))</footer></main></body></html>

        """
    }

    static func svg(_ c: Chart) -> String {
        let w = 860.0, h = 280.0, left = 64.0, right = 12.0, top = 12.0, bottom = 34.0
        let n = max(2, c.series.map(\.points.count).max() ?? 2), most = c.top
        func x(_ i: Int) -> Double { left + (w - left - right) * Double(i) / Double(n - 1) }
        func y(_ v: Double) -> Double { h - bottom - (h - top - bottom) * v / most }
        func f(_ v: Double) -> String { String(format: "%.1f", v) }
        var s = "<svg viewBox=\"0 0 \(Int(w)) \(Int(h))\" role=\"img\" aria-label=\"\(escape(c.series.map(\.name).joined(separator: ", "))) (\(escape(c.unit)))\">"
        for i in 0...4 {
            let v = most * Double(i) / 4
            s += "<line class=\"gridline\" x1=\"\(f(left))\" x2=\"\(f(w - right))\" y1=\"\(f(y(v)))\" y2=\"\(f(y(v)))\"/>"
            s += "<text x=\"\(f(left - 8))\" y=\"\(f(y(v) + 4))\" text-anchor=\"end\">\(most < 8 ? f(v) : String(Int(v.rounded())))</text>"
        }
        for i in stride(from: 0, to: n, by: max(1, n / 6)) {
            s += "<text x=\"\(f(x(i)))\" y=\"\(f(h - 12))\" text-anchor=\"middle\">\(i + 1)</text>"
        }
        if let l = c.limit { s += "<line class=\"limit\" x1=\"\(f(left))\" x2=\"\(f(w - right))\" y1=\"\(f(y(l)))\" y2=\"\(f(y(l)))\"/>" }
        for (i, r) in c.series.enumerated() where !r.points.isEmpty {
            s += "<polyline class=\"s\(i)\" points=\"\(r.points.enumerated().map { "\(f(x($0))),\(f(y($1)))" }.joined(separator: " "))\"/>"
        }
        s += "</svg><p class=\"legend\">"
        for (i, r) in c.series.enumerated() { s += "<span><i class=\"k\(i)\"></i>\(escape(r.name))</span>" }
        if let l = c.limit { s += "<span><i class=\"kl\"></i>\(escape(c.limitName ?? "")): \(most < 8 ? f(l) : String(Int(l.rounded()))) \(escape(c.unit))</span>" }
        return s + "<span>\(escape(c.unit)) · \(escape(c.xUnit))</span></p>"
    }

    static let style = """
    :root{--bg:#07080a;--card:#16181c;--text:#f4f5f7;--dim:#a9abb2;--line:#2b2e35;--good:#4cd964;--warning:#ffb340;--s0:#338ced;--s1:#e76624}
    @media print,(prefers-color-scheme:light){:root{--bg:#fff;--card:#f4f5f7;--text:#0b0c0e;--dim:#5c5f66;--line:#dcdee3;--good:#1b7a34;--warning:#a84300;--s0:#257de0;--s1:#c9500f}}
    *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:16px/1.5 -apple-system,system-ui,"Segoe UI",Roboto,sans-serif;-webkit-print-color-adjust:exact;print-color-adjust:exact}
    main{max-width:920px;margin:auto;padding:32px 20px}h2{font-size:20px;margin:36px 0 12px}h3{font-size:16px;margin:0}p{margin:4px 0}
    .brand{font-size:15px;font-weight:700}.sub,footer,.legend{color:var(--dim);font-size:14px}footer{margin-top:40px}
    .verdict{margin:20px 0;padding:28px;border-radius:20px;background:var(--card)}.verdict h3{font-size:32px;line-height:1.2}.verdict.good h3{color:var(--good)}.verdict.warning h3{color:var(--warning)}
    .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:12px}.card{padding:16px;border-radius:14px;background:var(--card);break-inside:avoid}.value{font-size:24px;font-weight:700}
    .card.warning h3{color:var(--warning)}table{width:100%;border-collapse:collapse}th,td{padding:8px 10px 8px 0;border-bottom:1px solid var(--line);text-align:left;vertical-align:top}
    th{font-weight:500;color:var(--dim)}td{font-variant-numeric:tabular-nums}.wide{overflow-x:auto}.list{font-size:14px}tr{break-inside:avoid}
    .meter{margin:14px 0;break-inside:avoid}.meter p{display:flex;justify-content:space-between}.track{height:10px;border-radius:5px;background:var(--line);overflow:hidden}.track i{display:block;height:100%;border-radius:5px;background:var(--dim)}
    .good .track i{background:var(--good)}.warning .track i{background:var(--warning)}svg{width:100%;height:auto}svg text{fill:var(--dim);font-size:13px}.gridline{stroke:var(--line)}.limit{stroke:var(--dim);stroke-width:1.5;stroke-dasharray:6 4}
    polyline{fill:none;stroke-width:2.5;stroke-linejoin:round;stroke-linecap:round}.s0{stroke:var(--s0)}.s1{stroke:var(--s1)}
    .legend span{margin-right:18px;white-space:nowrap}.legend i{display:inline-block;width:16px;height:4px;border-radius:2px;margin-right:6px;vertical-align:middle}.k0{background:var(--s0)}.k1{background:var(--s1)}.kl{background:var(--dim)}
    a.file{display:flex;justify-content:space-between;align-items:center;gap:12px;margin:10px 0;padding:18px;border-radius:14px;background:var(--card);color:var(--text);text-decoration:none}a.file b{display:block}a.file small{color:var(--dim)}
    """
}
