import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// File in motion (task Engine 26, item 2; server from 1f8de26). If a file on the server is moved or renamed during
// playback, stream, chapters, subtitles and disc contents answer `503 file_moving` with
// `Retry-After` until the scan has worked out where it is. The engine waits out the time and reads the same range
// again (`FileMotion`, up to 5 min); playback holds the position, shows "File is being moved" instead of aborting
// and continues with the same `dat-`. If a `404` follows, the file is permanently gone: notice, back to the
// library. The app does not play HLS (own engine), so that path does not apply here.

/// State of the motion for UI and control (the engine's state is not observed)
@Observable @MainActor
final class FileMotionDisplay {
    private(set) var snapshot = FileMotion.Status()
    @ObservationIgnored private var observer: UUID?

    func start() {
        guard observer == nil else { return }
        snapshot = FileMotion.shared.current
        observer = FileMotion.shared.observe { [weak self] s in
            Task { @MainActor in self?.snapshot = s }
        }
    }

    /// Is the current playback waiting for this file? (Chapters of another detail page do not count)
    func waiting(file: String?) -> Bool {
        snapshot.waiting && (snapshot.file == nil || file == nil || snapshot.file == file)
    }

    /// Seconds until the next attempt, rounded up; nil without a scheduled time
    func rest(_ now: Date = Date()) -> Int? {
        snapshot.nextAttempt.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) }
    }

    static func text(rest: Int?) -> String {
        if let r = rest, r > 0 { return String(localized: "File is being moved … continuing in \(r) s") }
        return String(localized: "File is being moved …")
    }

    /// The engine failed with a `404` after waiting for this file (at most 20 s ago)
    func isPermanentlyGone(file: String?, failure: String) -> Bool {
        let s = FileMotion.shared.current
        guard s.lastExit == .method, let end = s.lastEnd, Date().timeIntervalSince(end) < 20 else { return false }
        guard failure.contains("HTTP 404") || failure.contains("HTTP 410") else { return false }
        return s.file == nil || file == nil || s.file == file
    }

    /// For the control (`get_connection`, field `fileMotion`)
    static func json(_ s: FileMotion.Status) -> JSONValue {
        var o: [String: JSONValue] = [
            "waiting": .bool(s.waiting),
            "responses": .whole(s.responses),
            "next": .whole(s.next),
            "mode": .whole(s.method),
            "gave_up": .whole(s.givenUp),
            "deadline": .number(FileMotion.shared.deadline),
            "paths": .object(s.paths.mapValues { .whole($0) }),
        ]
        o["file"] = s.file.map(JSONValue.text) ?? .null
        o["since"] = s.since.map { .text(ConnectionWatchdog.iso($0)) } ?? .null
        o["next_attempt_in"] = s.nextAttempt.map { .number(max(0, ($0.timeIntervalSinceNow * 10).rounded() / 10)) } ?? .null
        o["last_exit"] = s.lastExit.map { .text($0.rawValue) } ?? .null
        o["last_duration"] = s.lastDuration.map { .number(($0 * 10).rounded() / 10) } ?? .null
        return .object(o)
    }
}

extension ServerConnection {
    /// A request to the server about a file (chapters, subtitle list): `503 file_moving` waits out the server's
    /// time (`detail_values.seconds`; the client does not pass the `Retry-After` header through) and asks again, like
    /// the engine does for the stream. After the deadline the error comes through.
    nonisolated static func withMotion<T: Sendable>(method: String, file: String,
                                                     _ work: @Sendable () async throws -> T) async throws -> T {
        try await FileMotion.shared.waitFor(method: method, file: file, notFound: { ($0 as? ControlError)?.status == 404 }) {
            do {
                return try await work()
            } catch let f as ControlError where FileInMotion.codes.contains(f.code) || FileInMotion.codes.contains(f.serverMessage?.code ?? "") {
                let sec = f.serverMessage?.values["seconds"]?.number ?? FileInMotion.unspecified
                throw FileInMotion(retryAfter: min(FileInMotion.limits.upperBound, max(FileInMotion.limits.lowerBound, sec)),
                                      fileID: f.serverMessage?.values["file_id"]?.text ?? file)
            }
        }
    }
}

/// Notice over playback while the engine waits for a file in motion (instead of "Buffering …")
struct FileMotionHint: View {
    let display: FileMotionDisplay

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { z in
            HStack(spacing: 10) {
                ProgressView()
                Text(FileMotionDisplay.text(rest: display.rest(z.date)))
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .combine)
            .identifier("file_moving")
        }
    }
}

/// Short notice over the library (e.g. after a playback whose file is permanently gone): not focusable,
/// disappears by itself
struct NoticeBar: View {
    let text: String
    var symbol = "exclamationmark.triangle"
    var identifier = "message-bar"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .identifier(identifier)
        .allowsHitTesting(false)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

@MainActor
enum FileMotionEnd {
    /// Playback failed and no other storage location helped: if it was a `404` after waiting for the file,
    /// close playback and say why in the library. Progress stays on the server (the title keeps
    /// its identifier); the lists fetch the new state (unavailable).
    @discardableResult
    static func check(server: ServerConnection, session: AppSession, engine: PlaybackEngine, ui: AppUI) async -> Bool {
        guard case .failed(let m) = engine.state, let t = session.titleID,
              ui.fileMotion.isPermanentlyGone(file: session.fileID, failure: m) else { return false }
        let name = ui.titleState(t).heading
        LaunchArguments.log("MOTION \(session.fileID ?? "?") permanently gone (\(m)): back to the library")
        session.closeNow(engine: engine)
        ui.showNotice(String(localized: "“\(name)”: The file is no longer on the server."), identifier: "file_path")
        // The title is now unavailable: reload the reason for tile and detail page, detail page fresh
        await Availability.reloadReasons(server)
        ui.titleState(t).stale()
        await ui.titleState(t).loadIfNeeded(server)
        ui.continueWatching.stale()
        return true
    }
}
