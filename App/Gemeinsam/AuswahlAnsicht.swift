import CineviaEngine
import SwiftUI
import UniformTypeIdentifiers

/// Startbildschirm. iPhone und tvOS: ein Stapel (Auswahl -> Mediathek -> Serie -> Titel). Mac und iPad in voller
/// Breite: Seitenleiste (Mediathek: Alle, Filme, Serien; Server; Adresse & Dateien) und rechts der Stapel.
/// In beiden Formen ist `oberflaeche.pfad` der ganze Weg (die Steuerung liest und setzt ihn); in der geteilten
/// Ansicht bestimmt sein erstes Glied, was die Seitenleiste zeigt.
///
/// Die Auswahl selbst: URL eingeben oder Datei/Blu-ray-Ordner waehlen. Auf tvOS gibt es keinen Dateidialog: dort
/// werden die Dateien und Blu-ray-Ordner im Dokumente-Ordner der App aufgelistet (fuer Tests per `simctl`
/// hineinkopiert); eine Disc per HTTP wird als Adresse mit "/" am Ende geoeffnet.
struct AuswahlAnsicht: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(Sitzung.self) private var sitzung
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(AppEinstellungen.self) private var einstellungen
    @Environment(ServerVerbindung.self) private var server
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var breite
    #endif
    @State private var dateiDialog = false
    @State private var dialogTypen: [UTType] = Self.dateitypen
    @FocusState private var fokus: String?

    var body: some View {
        Group {
            #if os(macOS)
            geteilt
            #elseif os(iOS)
            if breite == .regular { geteilt } else { stapel }
            #else
            stapel
            #endif
        }
        #if !os(tvOS)
        .fileImporter(isPresented: $dateiDialog, allowedContentTypes: dialogTypen) { ergebnis in
            if case let .success(url) = ergebnis { oeffne(url) }
        }
        #endif
        .onAppear { sitzung.ladeLokaleDateien() }
        // Ablage > Datei oeffnen (Cmd-O)
        .onChange(of: oberflaeche.dateiOeffnen, initial: true) { _, neu in
            guard neu else { return }
            oberflaeche.dateiOeffnen = false
            dialogTypen = Self.dateitypen
            dateiDialog = true
        }
    }

    private var stapel: some View {
        return NavigationStack(path: oberflaeche.pfadDesStapels) {
            auswahl
                .navigationDestination(for: Oberflaeche.Ziel.self) { $0.ansicht }
        }
    }

    #if !os(tvOS)
    private var geteilt: some View {
        NavigationSplitView {
            Seitenleiste()
        } detail: {
            NavigationStack(path: unterpfad) {
                Group {
                    switch oberflaeche.pfad.first {
                    case .mediathek?: MediathekListe()
                    case .server?: ServerFindenAnsicht()
                    default: auswahl
                    }
                }
                .navigationDestination(for: Oberflaeche.Ziel.self) { $0.ansicht }
            }
        }
    }

    /// Der Stapel rechts: `pfad` ohne das erste Glied (das waehlt die Seitenleiste)
    private var unterpfad: Binding<[Oberflaeche.Ziel]> {
        Binding {
            switch oberflaeche.pfad.first {
            case .mediathek?, .server?: Array(oberflaeche.pfad.dropFirst())
            default: oberflaeche.pfad
            }
        } set: { neu in
            switch oberflaeche.pfad.first {
            case .mediathek?, .server?: oberflaeche.setzeVomStapel([oberflaeche.pfad[0]] + neu)
            default: oberflaeche.setzeVomStapel(neu)
            }
        }
    }
    #endif

    private var auswahl: some View {
        @Bindable var o = oberflaeche
        return Form {
            MediathekEinstieg(fokus: $fokus)
            Section("Adresse") {
                TextField("https://server/film.mkv oder …/disc/", text: $o.adresse)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit(oeffneAdresse)
                    .steuerbar("adresse", fokus: $fokus)
                Button("Abspielen", action: oeffneAdresse)
                    .disabled(URL(string: oberflaeche.adresse)?.scheme == nil)
                    .steuerbar("abspielen", fokus: $fokus)
            }
            #if !os(tvOS)
            Section("Datei") {
                Button("Datei wählen …") { dialogTypen = Self.dateitypen; dateiDialog = true }
                Button("Blu-ray-Ordner wählen …") { dialogTypen = [.folder]; dateiDialog = true }
            }
            #endif
            if !sitzung.lokaleDateien.isEmpty {
                Section("Dateien auf diesem Gerät") {
                    ForEach(Array(sitzung.lokaleDateien.enumerated()), id: \.element) { i, url in
                        Button(url.lastPathComponent) { oeffne(url) }
                            .steuerbar("datei:\(i)", fokus: $fokus)
                    }
                }
            }
            if !sitzung.zuletzt.isEmpty {
                Section("Zuletzt") {
                    ForEach(Array(sitzung.zuletzt.enumerated()), id: \.element) { i, url in
                        Button(url.isFileURL ? url.lastPathComponent : url.absoluteString) { oeffne(url) }
                            .steuerbar("zuletzt:\(i)", fokus: $fokus)
                    }
                }
            }
            if case let .failed(meldung) = engine.state {
                Section("Fehler") { Text(meldung).foregroundStyle(Color.fehler) }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(Produkt.name)
        .toolbar {
            Button("Einstellungen", systemImage: "gearshape") { oberflaeche.einstellungen = true }
                .focused($fokus, equals: "einstellungen")
                .kennung("einstellungen")
                #if os(macOS)
                .keyboardShortcut(",", modifiers: .command)
                #endif
        }
        .fokusAbgleich($fokus)
    }

    static var dateitypen: [UTType] {
        [UTType(filenameExtension: "mkv"), UTType(filenameExtension: "webm"), UTType(filenameExtension: "m2ts"),
         UTType(filenameExtension: "mpls"), .mpeg2TransportStream, .movie].compactMap { $0 }
    }

    private func oeffneAdresse() {
        guard let url = URL(string: oberflaeche.adresse.trimmingCharacters(in: .whitespaces)), url.scheme != nil else { return }
        oeffne(url)
    }

    private func oeffne(_ url: URL) {
        sitzung.oeffnen(url, engine: engine, autoplay: einstellungen.autoplay, audiosprache: einstellungen.tonsprache,
                        untertitelsprache: einstellungen.untertitelsprache)
    }
}

#if !os(tvOS)
/// Seitenleiste fuer Mac und iPad. Auswahl = erstes Glied von `pfad` (und der Filter der Mediathek).
private struct Seitenleiste: View {
    @Environment(Oberflaeche.self) private var oberflaeche
    @Environment(ServerVerbindung.self) private var server

    private var auswahl: Binding<String?> {
        Binding {
            switch oberflaeche.pfad.first {
            case .mediathek?: "mediathek:\(oberflaeche.bereich.rawValue)"
            case .server?: "server"
            default: "auswahl"
            }
        } set: { neu in
            guard let neu else { return }
            if neu.hasPrefix("mediathek:"), let b = Oberflaeche.Bereich(rawValue: String(neu.dropFirst(10))) {
                oberflaeche.bereich = b
                oberflaeche.pfad = [.mediathek]
            } else if neu == "server" {
                oberflaeche.pfad = [.server]
                server.starteSuche()
            } else {
                oberflaeche.pfad = []
            }
        }
    }

    var body: some View {
        List(selection: auswahl) {
            if server.gekoppelt {
                Section(server.eingetragen?.name ?? String(localized: "Mediathek")) {
                    // Bereiche der Mediathek (Engine 51); "Bibliothek" behaelt die Kennung `leiste:alle` (alle Titel)
                    ForEach(Oberflaeche.Bereich.allCases.filter { $0 != .suche }) { b in
                        Label(b.name, systemImage: b.symbol).tag("mediathek:\(b.rawValue)")
                            .kennung(b == .bibliothek ? "leiste:alle" : "leiste:\(b.rawValue)")
                    }
                }
            }
            Section("Quellen") {
                Label(server.gekoppelt ? "Server" : "Server verbinden", systemImage: "server.rack").tag("server").kennung("leiste:server")
                Label("Adresse & Dateien", systemImage: "link").tag("auswahl").kennung("leiste:auswahl")
            }
        }
        .navigationTitle(Produkt.name)
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        #endif
        .toolbar {
            Button("Einstellungen", systemImage: "gearshape") { oberflaeche.einstellungen = true }
                .kennung("einstellungen")
        }
    }
}
#endif
