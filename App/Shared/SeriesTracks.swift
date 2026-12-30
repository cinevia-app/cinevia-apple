import CineviaControl
import CineviaEngine
import Foundation

// Audio and subtitle language per series: the next episode starts like the last one was watched, instead of with the
// general settings again. Remembered by language, not by track number, because the numbers differ between episodes. Choosing
// what the settings say anyway forgets the exception; so "What was that?" (subtitles on for a moment, then off) leaves
// nothing behind. On this device, per server and profile.

@MainActor
final class SeriesTracks {
    struct Choice: Codable, Equatable {
        /// ISO 639-2/B; nil: as in the settings
        var audio: String?
        /// Language, "" = off; nil: as in the settings
        var subtitle: String?
        var changed = Date()

        var isEmpty: Bool { audio == nil && subtitle == nil }
    }

    nonisolated static let key = "app.series_tracks"
    /// More series than anybody watches at the same time; the oldest choices go first
    nonisolated static let limit = 300

    private let defaults: UserDefaults
    private var all: [String: Choice]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        all = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Choice].self, from: $0) } ?? [:]
    }

    func choice(_ series: String?) -> Choice? { series.flatMap { all[$0] } }

    func audio(_ language: String, series: String, standard: String) {
        update(series) { $0.audio = Self.exception(language, standard: standard) }
    }

    /// `language` nil: subtitles off
    func subtitle(_ language: String?, series: String, standard: String) {
        update(series) { $0.subtitle = Self.exception(language ?? "", standard: standard) }
    }

    /// Pure logic (self-check): nil if the settings lead to the same. An unknown language cannot be found again.
    nonisolated static func exception(_ language: String, standard: String) -> String? {
        if language == "und" || language == standard { return nil }
        if !language.isEmpty, !standard.isEmpty, Language.equal(language, standard) { return nil }
        return language
    }

    private func update(_ series: String, _ change: (inout Choice) -> Void) {
        var c = all[series] ?? Choice()
        change(&c)
        c.changed = Date()
        all[series] = c.isEmpty ? nil : c
        if all.count > Self.limit, let oldest = all.min(by: { $0.value.changed < $1.value.changed })?.key { all[oldest] = nil }
        defaults.set(try? JSONEncoder().encode(all), forKey: Self.key)
    }
}

extension AppSession {
    /// The user chose an audio track (track list, sound panel, keyboard, remote): applies now and to the next episodes
    func selectAudio(_ number: UInt64, engine: PlaybackEngine) {
        engine.selectAudioTrack(number)
        guard let series, let t = engine.tracks.first(where: { $0.number == number && $0.kind == "audio" }), !t.language.isEmpty else { return }
        seriesTracks.audio(t.language, series: series, standard: standardLanguages.audio)
    }

    /// The user chose subtitles, nil: off
    func selectSubtitle(_ number: UInt64?, engine: PlaybackEngine) {
        engine.selectSubtitleTrack(number)
        guard let series else { return }
        let t = number.flatMap { n in engine.tracks.first { $0.number == n && $0.kind == "subtitle" } }
        // Forced subtitles come by themselves: like off
        if number == nil || t?.detail.contains("forced") == true {
            seriesTracks.subtitle(nil, series: series, standard: standardLanguages.subtitle)
        } else if let t, !t.language.isEmpty {
            seriesTracks.subtitle(t.language, series: series, standard: standardLanguages.subtitle)
        }
    }
}
