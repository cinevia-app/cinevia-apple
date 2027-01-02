import CineviaControl
import CineviaProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Export of checks and playback log: as a report to read, as numbers to calculate with, as raw data. iPhone, iPad and Mac share or
/// save the files. tvOS can do neither: there a QR code leads the phone to the files, straight from the Apple TV.
@MainActor
enum PerformanceExport {
    enum Scope: String, CaseIterable { case shown, checks, playbacks, all }

    struct Choice: Equatable {
        var scope = Scope.shown
        /// Without names of devices, folders and films
        var anonymous = false
    }

    struct Item: Identifiable, Equatable {
        var file: ReportFile, title: String, detail: String, symbol: String
        var id: String { file.name }
    }

    static func text(_ s: Scope) -> String {
        switch s {
        case .shown: String(localized: "This Check")
        case .checks: String(localized: "All Checks")
        case .playbacks: String(localized: "Playback Log")
        case .all: String(localized: "Everything")
        }
    }

    static func scopes(_ l: PerformanceStore) -> [Scope] {
        Scope.allCases.filter { s in
            switch s {
            case .shown: l.shown != nil
            case .checks: l.history.contains { $0.check != nil }
            case .playbacks: l.history.contains { $0.playback != nil }
            case .all: !l.history.isEmpty
            }
        }
    }

    static func items(_ l: PerformanceStore) -> [Item] {
        let c = l.export
        var reports: [PerformanceReport] = switch c.scope {
        case .shown: [l.shown].compactMap { $0 }
        case .checks: l.history.filter { $0.check != nil }
        case .playbacks: l.history.filter { $0.playback != nil }
        case .all: l.history
        }
        guard !reports.isEmpty else { return [] }
        var main = c.scope == .playbacks ? nil : l.shown
        // Together, so that the same folder has the same number in both
        if c.anonymous {
            let all = PerformanceTables.anonymous(reports + [main].compactMap { $0 }, device: String(localized: "Device"), folder: String(localized: "Folder"))
            if main != nil { main = all.last }
            reports = Array(all.prefix(reports.count))
        }
        let titles = c.anonymous ? [:] : l.titles
        let d = PerformanceReportBuilder.document(check: main, reports: reports, titles: titles)
        let nodes = main.map { PerformanceNode.all($0.check, $0.result) } ?? []
        let day = Date().formatted(.iso8601.year().month().day())
        let base = String(localized: "\(Product.name)-Performance", comment: "File name, only letters without accents, digits and hyphens") + "-" + day
        let tables = PerformanceTables.all(reports, titles: titles)
        var out: [Item] = []
        func add(_ ending: String, _ type: String, _ data: Data?, _ title: String, _ detail: String, _ symbol: String) {
            guard let data else { return }
            out.append(Item(file: ReportFile(name: "\(base).\(ending)", type: type, data: data), title: title, detail: detail, symbol: symbol))
        }
        add("pdf", "application/pdf", PerformancePaper.pdf(d, nodes: nodes), "PDF", String(localized: "The whole report, to read and print"), "doc.richtext")
        add("png", "image/png", PerformancePaper.picture(d, nodes: nodes), String(localized: "Picture"), String(localized: "The most important things at a glance, to send"), "photo")
        add("xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", ExcelFile.data(tables, sheet: sheet, column: column, value: value), "Excel",
            String(localized: "All numbers in sheets, also for Numbers"), "tablecells")
        add("html", "text/html; charset=utf-8", Data(d.html(language: Locale.current.language.languageCode?.identifier ?? "en").utf8), String(localized: "Web Page"),
            String(localized: "Opens in every browser, also offline"), "globe")
        add("md", "text/markdown; charset=utf-8", Data(d.markdown.utf8), "Text", String(localized: "For notes, tickets and forums (Markdown)"), "text.alignleft")
        add("json", "application/json", json(reports, titles), String(localized: "Raw Data"), String(localized: "Every measured value, for programs (JSON)"), "curlybraces")
        let csv = tables.map { ReportFile(name: "\($0.name).csv", type: "text/csv; charset=utf-8", data: $0.csv) }
        add("csv.zip", "application/zip", ZipArchive.data(csv), "CSV", String(localized: "\(csv.count) tables for evaluation, packed as ZIP"), "tablecells.badge.ellipsis")
        add("zip", "application/zip", ZipArchive.data(out.dropLast().map(\.file) + csv.map { ReportFile(name: "csv/" + $0.name, type: "", data: $0.data) }), String(localized: "Everything in One"),
            String(localized: "All formats together as ZIP"), "archivebox")
        return out
    }

    private struct Raw: Encodable {
        var app: String, version: String, exported_at: String, films: [String: String], reports: [PerformanceReport]
    }

    private static func json(_ r: [PerformanceReport], _ titles: [String: String]) -> Data? {
        let e = JSONEncoder(), used = Set(r.compactMap(\.playback?.titleId))
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? e.encode(Raw(app: Product.name, version: Product.version, exported_at: Date().formatted(.iso8601), films: titles.filter { used.contains($0.key) }, reports: r))
    }

    static func elements(_ l: PerformanceStore) -> [ViewState.Element] {
        scopes(l).map { .init(id: "performance_scope:\($0.rawValue)", kind: "button", text: text($0), details: $0 == l.export.scope ? "selected" : nil) }
            + [.init(id: "performance_anonymous", kind: "toggle", text: String(localized: "Leave Out Names"), details: l.export.anonymous ? "true" : "false")]
            + (l.exportLink.map { [.init(id: "performance_export_link", kind: "text", text: $0, active: false)] } ?? [])
    }

    // MARK: Names in the Excel file

    static func sheet(_ name: String) -> String {
        switch name {
        case "checks": String(localized: "Checks")
        case "speed": String(localized: "Speed per Second")
        case "disks": String(localized: "Disks")
        case "findings": String(localized: "Findings")
        case "playbacks": String(localized: "Playbacks")
        case "stalls": String(localized: "Stalls")
        case "before_stalls": String(localized: "Before the Stalls")
        default: name
        }
    }

    /// Codes of the protocol in words; the CSV files keep the codes
    static func value(_ column: String, _ x: String) -> String {
        switch column {
        case "bottleneck", "finding": PerformanceText.title(PerformanceFinding(.init(rawValue: x), .disk, .hint))
        case "cause": PerformanceText.cause(.init(rawValue: x))
        case "connection": PerformanceReportBuilder.link(.init(rawValue: x))
        case "plays_dvd", "plays_bluray", "plays_uhd": PerformanceText.grade(.init(rawValue: x)).text
        case "transfer": x == "film" ? String(localized: "Film") : String(localized: "Network")
        case "weight": x == "problem" ? String(localized: "Problem") : String(localized: "Hint")
        case "area":
            switch x {
            case "disk": String(localized: "Disk")
            case "server": String(localized: "Server")
            case "network": String(localized: "Network")
            case "player": String(localized: "This Device")
            case "screen": String(localized: "TV", comment: "The television set")
            default: x
            }
        default: x
        }
    }

    static func column(_ name: String) -> String {
        switch name {
        case "measured_at": String(localized: "Measured")
        case "started_at": String(localized: "Started")
        case "stalled_at": String(localized: "Time of the Stall")
        case "device": String(localized: "Device")
        case "bottleneck": String(localized: "Bottleneck")
        case "network_mbit": String(localized: "Network (Mbit/s)")
        case "network_slowest_second_mbit": String(localized: "Network, Slowest Second (Mbit/s)")
        case "film_mbit": String(localized: "Film (Mbit/s)")
        case "film_slowest_second_mbit": String(localized: "Film, Slowest Second (Mbit/s)")
        case "response_ms": String(localized: "Response (ms)")
        case "response_under_load_ms": String(localized: "Response Under Load (ms)")
        case "jitter_ms": String(localized: "Variation (ms)")
        case "connection": String(localized: "Connection")
        case "device_model": String(localized: "Device Model")
        case "device_system": String(localized: "System")
        case "server_model": String(localized: "Server Model")
        case "server_temperature_c": String(localized: "Server (°C)")
        case "server_cpu_cinevia_percent": String(localized: "Load by Cinevia (%)")
        case "server_cpu_others_percent": String(localized: "Load by Others (%)")
        case "server_memory_free_gb": String(localized: "Free Memory (GB)")
        case "plays_dvd": "DVD"
        case "plays_bluray": "Blu-ray"
        case "plays_uhd": "4K"
        case "transfer": String(localized: "Transfer")
        case "second": String(localized: "Second")
        case "mbit": "Mbit/s"
        case "folder": String(localized: "Folder")
        case "disk_mbit": String(localized: "Speed (Mbit/s)")
        case "disk_slowest_mbit": String(localized: "Slowest Place (Mbit/s)")
        case "access_ms": String(localized: "Access (ms)")
        case "access_longest_ms": String(localized: "Longest Access (ms)")
        case "first_access_ms": String(localized: "First Access (ms)")
        case "raid": "RAID"
        case "usb_mbit": "USB (Mbit/s)"
        case "free_gb": String(localized: "Free (GB)")
        case "failure": String(localized: "Failure")
        case "finding": String(localized: "Finding")
        case "area": String(localized: "Area")
        case "weight": String(localized: "Weight", comment: "How serious a finding is")
        case "measured": String(localized: "Measured Value")
        case "needed": String(localized: "Needed")
        case "film": String(localized: "Film")
        case "played_seconds": String(localized: "Played (s)")
        case "start_ms": String(localized: "Start (ms)")
        case "average_mbit": String(localized: "Received (Mbit/s)")
        case "needed_mbit": String(localized: "Film Needs (Mbit/s)")
        case "needed_peak_mbit": String(localized: "Film Needs at Most (Mbit/s)")
        case "dropped_frames": String(localized: "Lost Frames")
        case "stalls": String(localized: "Stalls")
        case "position_seconds": String(localized: "Position (s)")
        case "stalled_seconds": String(localized: "Stood Still (s)")
        case "cause": String(localized: "Cause")
        case "server_work": String(localized: "Work of the Server")
        case "received_mbit": String(localized: "Received (Mbit/s)")
        case "buffer_mb": String(localized: "Buffer (MB)")
        case "picture_lead_seconds": String(localized: "Pictures Ahead (s)")
        case "device_cpu_percent": String(localized: "Load of the Device (%)")
        default: name
        }
    }
}

/// Identifiers: performance_scope:<scope>, performance_anonymous, performance_file:<ending>, performance_save:<ending>, performance_qr
struct PerformanceExportView: View {
    @Environment(AppUI.self) private var ui
    @Environment(\.scenePhase) private var scene
    @FocusState private var focus: String?
    @State private var items: [PerformanceExport.Item] = []
    @State private var ready = false
    #if os(tvOS)
    @State private var share: ReportShare?
    @State private var address: URL?
    #else
    @State private var folder: URL?
    @State private var saving: PerformanceExport.Item?
    #endif

    private struct Key: Equatable { var choice: PerformanceExport.Choice, active: Bool, titles: Int }

    var body: some View {
        let l = ui.performance
        PerformanceStage(tone: nil) { narrow in
            ExportIntro()
            choice(l)
            if ready { result(narrow) } else { ProgressView().controlSize(.large).frame(maxWidth: .infinity).padding(60) }
        }
        .performanceTitle("Export")
        // tvOS takes the port away from an app in the background: a new one when it comes back
        .task(id: Key(choice: l.export, active: scene != .background, titles: l.titles.count)) { await make(l) }
        .onDisappear {
            leave()
            l.exportOpen = false
            // Settings closed as a whole: the page below is gone as well
            if !ui.settings { l.open = false }
        }
        .focusSync($focus)
        #if !os(tvOS)
        .fileExporter(isPresented: Binding(get: { saving != nil }, set: { if !$0 { saving = nil } }), document: saving.map { ExportDocument(data: $0.file.data) },
                      contentType: saving.flatMap { UTType(filenameExtension: ($0.file.name as NSString).pathExtension) } ?? .data, defaultFilename: saving?.file.name) { _ in saving = nil }
        #endif
    }

    @ViewBuilder private func choice(_ l: PerformanceStore) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(PerformanceExport.scopes(l), id: \.self) { s in
                    Button(PerformanceExport.text(s)) { l.export.scope = s }
                        .buttonStyle(ChipStyle(selected: l.export.scope == s))
                        .accessibilityAddTraits(l.export.scope == s ? .isSelected : [])
                        .controllable("performance_scope:\(s.rawValue)", focus: $focus)
                }
            }
            .padding(.vertical, 12).padding(.horizontal, 6)
        }
        .scrollClipDisabled()
        .performanceFocusSection()
        VStack(alignment: .leading, spacing: 8) {
            Button { l.export.anonymous.toggle() } label: {
                Label("Leave Out Names", systemImage: l.export.anonymous ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(ChipStyle(selected: l.export.anonymous))
            .accessibilityAddTraits(l.export.anonymous ? .isSelected : [])
            .controllable("performance_anonymous", focus: $focus)
            PerformanceNote(text: "Names of devices, folders and films are left out, for example for a forum or a support request.")
        }
        .performanceFocusSection()
    }

    #if os(tvOS)
    @ViewBuilder private func result(_ narrow: Bool) -> some View {
        if let address {
            HStack(alignment: .center, spacing: 60) {
                QRCode(text: address.absoluteString).frame(width: 400, height: 400).padding(24)
                    .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.white))
                VStack(alignment: .leading, spacing: 18) {
                    ExportList(items: items)
                }
            }
            .performanceFocus()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("QR code to the files") + Text(verbatim: ": " + items.map(\.title).joined(separator: ", ")))
            .identifier("performance_qr")
            PerformanceNote(text: "The phone has to be in the same network. The files come straight from this Apple TV, and only while this page is open.")
        } else {
            PerformanceFindingCard(c: .init(String(localized: "The files cannot be offered"), text: String(localized: "This Apple TV has no address in the home network right now. The export also works in Cinevia on iPhone, iPad and Mac."), tone: .warning))
                .performanceFocus()
        }
    }
    #else
    @ViewBuilder private func result(_ narrow: Bool) -> some View {
        PerformanceGrid(columns: narrow ? 1 : 2) {
            ForEach(items) { i in
                ExportCard(i: i, url: folder?.appendingPathComponent(i.file.name)) { saving = i }
            }
        }
    }
    #endif

    private func make(_ l: PerformanceStore) async {
        leave()
        guard scene != .background else { return }
        if !PerformanceExport.scopes(l).contains(l.export.scope), let s = PerformanceExport.scopes(l).last { l.export.scope = s; return }
        // The choice reacts at once, the files follow
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let new = PerformanceExport.items(l)
        #if os(tvOS)
        let page = ReportShare.page(title: String(localized: "\(Product.name) Performance Report"),
                                    intro: String(localized: "Tap a format. The files are available while the export is open on the Apple TV."),
                                    files: new.map { ($0.file, $0.title, $0.detail) }, language: Locale.current.language.languageCode?.identifier ?? "en")
        let s = try? ReportShare(files: new.map(\.file), page: page)
        let a = await s?.start()
        guard !Task.isCancelled else { s?.stop(); return }
        (share, address, l.exportLink) = (s, a, a?.absoluteString)
        #else
        let f = Self.root.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        for i in new { try? i.file.data.write(to: f.appendingPathComponent(i.file.name)) }
        folder = f
        #endif
        items = new
        ready = true
    }

    private func leave() {
        #if os(tvOS)
        share?.stop()
        (share, address, ui.performance.exportLink) = (nil, nil, nil)
        ready = false
        #else
        // Everything from the last time, but not what another app is just taking over from this one
        for u in (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent != folder?.lastPathComponent {
            try? FileManager.default.removeItem(at: u)
        }
        #endif
    }

    #if !os(tvOS)
    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent("PerformanceExport")
    #endif
}

private struct ExportIntro: View {
    @Environment(\.performanceTheme) private var t
    var body: some View {
        VStack(alignment: .leading, spacing: 12 * t.scale) {
            Text("Take the results with you").font(t.font(56, .heavy)).foregroundStyle(t.text)
            Group {
                #if os(tvOS)
                Text("Choose what to export and point your phone’s camera at the code.")
                #else
                Text("Choose what to export, then the format.")
                #endif
            }
            .font(t.font(28)).foregroundStyle(t.text.opacity(0.85))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if os(tvOS)
private struct ExportList: View {
    let items: [PerformanceExport.Item]
    @Environment(\.performanceTheme) private var t
    var body: some View {
        ForEach(items) { i in
            HStack(spacing: 20) {
                Image(systemName: i.symbol).foregroundStyle(t.first).frame(width: 48)
                VStack(alignment: .leading, spacing: 1) {
                    Text(i.title).font(t.font(25, .bold)).foregroundStyle(t.text)
                    Text(i.detail).font(t.font(20)).foregroundStyle(t.dim)
                }
            }
            .font(t.font(28))
        }
    }
}
#else
private struct ExportCard: View {
    let i: PerformanceExport.Item
    let url: URL?
    let save: () -> Void
    @Environment(\.performanceTheme) private var t

    var body: some View {
        let ending = String(i.file.name.split(separator: ".", maxSplits: 1).last ?? "")
        HStack(spacing: 14) {
            Image(systemName: i.symbol).font(t.font(40)).foregroundStyle(t.first).frame(width: 60 * t.scale)
            VStack(alignment: .leading, spacing: 2) {
                Text(i.title).font(t.font(27, .bold)).foregroundStyle(t.text)
                Text(i.detail).font(t.font(21)).foregroundStyle(t.dim)
                Text(i.file.data.count.formatted(.byteCount(style: .file))).font(t.font(19)).foregroundStyle(t.dim)
            }
            Spacer(minLength: 0)
            Button(action: save) { Image(systemName: "square.and.arrow.down").frame(width: 44, height: 44) }
                .accessibilityLabel("Save \(i.title)").identifier("performance_save:\(ending)")
            if let url {
                ShareLink(item: url) { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
                    .accessibilityLabel("Share \(i.title)").identifier("performance_file:\(ending)")
            }
        }
        .buttonStyle(.plain).font(t.font(34)).foregroundStyle(t.text)
        .padding(20 * t.scale)
        .background(RoundedRectangle(cornerRadius: 24 * t.scale, style: .continuous).fill(t.card))
    }
}

private struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
#endif
