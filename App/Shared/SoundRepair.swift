import CineviaControl
import CineviaEngine
import CineviaProtocol
import Foundation
import SwiftUI

// "Repair sound": a version whose language exists only as DTS plays through the app's own core decoder and sounds wrong.
// The server can create a Dolby track from it once (job `convert_audio`, docs/companion-audio.md). The app says so where
// it matters (player, detail page), starts the job, follows it, and switches the running film over when it is done.

extension CompanionAudio {
    /// Audio tracks of the version that only play with limitations and have no equivalent track in the same language
    static func limitedTracks(_ audio: [AudioTrack]) -> [AudioTrack] { AudioSubstitute.missing(audio, limited: limited) }

    /// The track that would play is limited: preferred language, otherwise the version's default track
    static func limitedChoice(_ audio: [AudioTrack], language: String) -> AudioTrack? {
        let own = language.isEmpty ? [] : audio.filter { LanguageCode.equal($0.language ?? "und", language) }
        let pool = own.isEmpty ? [audio.first { $0.standard == true } ?? audio.first].compactMap { $0 } : own
        let limited = limitedTracks(audio)
        return pool.first { p in limited.contains { $0.track == p.track } }
    }
}

@Observable @MainActor
final class SoundRepair {
    enum Phase: Equatable {
        case none, starting
        case waiting(Int?)
        case running(progress: Double, rest: Int?)
        case done
        case failed(String)
    }

    /// Per version (`file_id`)
    private(set) var phases: [String: Phase] = [:]
    @ObservationIgnored private var jobs: [String: String] = [:]
    /// Polling per version: player and detail page share one
    @ObservationIgnored private var follower: [String: Task<Void, Never>] = [:]

    /// "German" without the code in parentheses, for sentences
    static func language(_ code: String?) -> String {
        guard let code, code != "und", let n = Locale.current.localizedString(forLanguageCode: Language.short(code)) else {
            return String(localized: "This track", comment: "Sentence start instead of a language name")
        }
        return n.prefix(1).uppercased() + n.dropFirst()
    }

    func phase(_ file: String?) -> Phase { file.flatMap { phases[$0] } ?? .none }

    func isOpen(_ file: String?) -> Bool {
        switch phase(file) {
        case .starting, .waiting, .running: true
        default: false
        }
    }

    static func phase(of a: Job) -> Phase {
        switch a.status {
        case .waiting: .waiting(a.space)
        case .running: .running(progress: min(max(a.progress ?? 0, 0), 1), rest: a.remainingTime)
        case .done: .done
        case .failure: .failed(TaskText.message(a) ?? TaskText.status(.failure))
        default: .none
        }
    }

    /// Is the server's queue already working on this version? Then the display follows that job.
    func look(for file: String, server: ServerConnection) async {
        guard follower[file] == nil, server.paired, let c = server.client,
              let l = try? await c.json(Listing<Job>.self, "GET", "/jobs", query: [URLQueryItem(name: "limit", value: "100")]),
              let a = l.items.first(where: { $0.kind == .convertAudio && $0.fileId == file && ($0.status == .waiting || $0.status == .running) })
        else { return }
        follow(a, file: file, server: server)
    }

    func start(file: String, server: ServerConnection, cache: TaskStore) async {
        guard !isOpen(file) else { return }
        phases[file] = .starting
        do {
            follow(try await cache.create(JobCreation(kind: .convertAudio, fileId: file), server: server), file: file, server: server)
        } catch {
            phases[file] = .failed(ErrorText.display(error))
            // Perhaps the queue was faster: then its job is the answer
            await look(for: file, server: server)
        }
    }

    private func follow(_ a: Job, file: String, server: ServerConnection) {
        jobs[file] = a.id
        phases[file] = Self.phase(of: a)
        guard follower[file] == nil else { return }
        follower[file] = Task { [weak self] in
            defer { self?.follower[file] = nil }
            while !Task.isCancelled {
                guard let self, self.isOpen(file), let id = self.jobs[file] else { return }
                try? await Task.sleep(for: .seconds(4))
                // Server briefly gone: keep the last state and ask again
                guard let c = server.client, let j = try? await c.json(Job.self, "GET", "/jobs/\(id)") else { continue }
                self.phases[file] = Self.phase(of: j)
            }
        }
    }

    /// Switch the running film to the finished track, at the same position with the same language and subtitles
    static func switchOver(server: ServerConnection, session: AppSession, engine: PlaybackEngine, settings: AppSettings, ui: AppUI) async {
        guard let title = session.titleID, let file = session.fileID else { return }
        let language = engine.tracks.first { $0.number == engine.selectedAudioTrack }?.language
        let subtitle = engine.selectedSubtitleTrack
        do {
            try await LibraryPlayback.startPlaying(title: title, file: file, fromPoint: engine.currentTime, server: server, session: session,
                                                   engine: engine, settings: settings)
        } catch {
            LaunchArguments.log("SOUND switch failed: \(error)")
            return
        }
        for _ in 0..<300 where engine.state != .playing {
            if case .failed = engine.state { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard session.fileID == file, engine.state == .playing else { return }
        if let language, engine.tracks.first(where: { $0.number == engine.selectedAudioTrack })?.language != language,
           let t = AppSession.audioForLanguage(engine.tracks, language) {
            engine.selectAudioTrack(t.number)
        }
        if engine.selectedSubtitleTrack != subtitle { engine.selectSubtitleTrack(subtitle) }
        if !engine.isAudioLimited { ui.showHint(String(localized: "Dolby audio is ready and switched on"), duration: 4) }
    }
}

/// State of the repair in words with a progress bar; player and detail page
struct SoundRepairStatus: View {
    let phase: SoundRepair.Phase
    var isPlaying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch phase {
            case .none, .done: EmptyView()
            case .starting: Text("The server is starting …")
            case .waiting(let n):
                Text(n.map { TaskText.space($0) } ?? TaskText.status(.waiting))
            case .running(let p, let rest):
                ProgressView(value: p).accessibilityLabel(Text("Conversion progress")).accessibilityValue(Text(TaskText.percent(p)))
                Text(verbatim: [TaskText.percent(p), rest.map(TaskText.remainingTime)].compactMap { $0 }.joined(separator: " · "))
            case .failed(let m): Text(m).foregroundStyle(Color.failure)
            }
            if isPlaying, case .running = phase {
                Text("The film keeps running. When the sound is ready, the player switches over by itself.")
            }
        }
        // In the player panel the height is tight: wrap instead of cutting the sentence off
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .identifier("sound_state")
    }
}

/// Card on the detail page: the chosen version's sound is limited, with the way out, and how far the server is overall
struct SoundCard: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let snapshot: TitleState
    let file: File
    let track: AudioTrack
    let focus: FocusState<String?>.Binding

    var body: some View {
        let repair = ui.soundRepair
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Limited audio").font(.headline).foregroundStyle(Color.warningText)
                Text("\(SoundRepair.language(track.language)) is only available as DTS here. This device cannot play that properly. Your server can create a Dolby track from it.")
                    .font(.callout).foregroundStyle(.secondaryText)
            }
            .accessibilityElement(children: .combine)
            .identifier("sound_limited")
            if repair.phase(file.id) != .none { SoundRepairStatus(phase: repair.phase(file.id)) }
            if !repair.isOpen(file.id) {
                if server.canMaintain == false {
                    Text("Creating it requires the permission maintain. Ask the server administrator.")
                        .font(.callout).foregroundStyle(.secondaryText).identifier("sound_hint")
                } else {
                    Button("Create Dolby Audio Now") { Task { await repair.start(file: file.id, server: server, cache: ui.jobs) } }
                        .controllable("sound_create", focus: focus)
                }
            }
            if let c = ui.converter.overview?.companionAudio, c.automatic, c.affected > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("All movies and episodes: \(c.with) of \(c.affected) done").font(.callout)
                    ProgressView(value: Double(min(c.with, c.affected)), total: Double(c.affected))
                    Text("The server works through the rest one after another and starts no new one while someone is watching.")
                        .font(.caption).foregroundStyle(.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .identifier("sound_overview")
            }
        }
        .task(id: file.id) {
            await repair.look(for: file.id, server: server)
            await ui.converter.loadOverviewIfStale(server)
        }
        .onChange(of: repair.phase(file.id)) { _, p in
            // The new track belongs to the version: fetch the title again, then this card disappears
            if p == .done { Task { await snapshot.reload(server) } }
        }
    }
}
