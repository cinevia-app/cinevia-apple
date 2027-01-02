import CineviaControl
import CineviaProtocol
import Foundation
import os
import QuartzCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// How fast the app starts and reacts: milestones from the process start, the time from a press to the moved focus, from opening a
/// title to its content. Signposts (subsystem `software.juergenkoller.cinevia`, category `Speed`) for Instruments in every
/// build; with the launch argument `-speed` (Debug and Release test only) also as a line in
/// `Documents/Diagnostics/speed.jsonl`. `scripts/speed-measure.py` starts the app many times and evaluates the lines.
@MainActor
enum Speed {
    enum Mark: String, CaseIterable {
        /// `PlaybackApp.init` begins and ends
        case appInit = "app_init", appReady = "app_ready"
        /// First view on screen; the path leads into the library
        case window, library
        /// First row content: a tile or a "Continue Watching" card
        case tile
        /// Header of the start page: title with its data, background image
        case headerTitle = "header_title", headerImage = "header_image"
        /// A focus is set: the remote has an effect
        case focus
        /// All images asked for so far are there (the last time this became true in the first 10 s)
        case images
    }

    private static let signposter = OSSignposter(subsystem: "software.juergenkoller.cinevia", category: "Speed")
    private(set) static var marks: [Mark: Double] = [:]
    /// Titles the header of the start page showed at launch: more than one means it changed before the viewer's eyes
    private(set) static var headers: [String] = []
    private static var imagesOpen = 0
    /// Press to moved focus, and press to the next frame after it (ms)
    private(set) static var focusMs: [Double] = []
    private(set) static var openings: [Opening] = []
    private static var opening: (kind: String, id: String, at: CFTimeInterval)?

    struct Opening { var kind: String; var id: String; var ms: Double; var longestGapMs: Double }

    static func sinceStart() -> Double? { CatalogLoad.processStart.map { (Date().timeIntervalSince($0) * 10_000).rounded() / 10 } }

    static func mark(_ m: Mark) {
        guard m == .images || marks[m] == nil, let ms = sinceStart() else { return }
        marks[m] = ms
        signposter.emitEvent("mark", "\(m.rawValue, privacy: .public)")
    }

    static func header(_ id: String, loaded: Bool) {
        if headers.last != id, headers.count < 20 { headers.append(id) }
        if loaded { mark(.headerTitle) }
    }

    static func imageAsked() { imagesOpen += 1 }
    static func imageDone() {
        imagesOpen = max(0, imagesOpen - 1)
        if imagesOpen == 0, (sinceStart() ?? .infinity) < 10_000 { mark(.images) }
    }

    /// The detail page shows the title's data
    static func contentShown(_ id: String) {
        guard let o = opening, o.id == id else { return }
        opening = nil
        // Visible with the next frame
        afterNextFrame {
            let ms = (CACurrentMediaTime() - o.at) * 1000
            openings.append(Opening(kind: o.kind, id: id, ms: ms, longestGapMs: 0))
            signposter.emitEvent("opened", "\(ms) ms")
        }
    }

    static func begin(_ kind: String, _ id: String) { opening = (kind, id, CACurrentMediaTime()) }

    private static func afterNextFrame(_ run: @escaping @MainActor () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { Task { @MainActor in run() } }
        CATransaction.commit()
    }

    #if DEBUG || TESTMODE
    // MARK: Measuring run (`-speed`)

    /// `-speed`: write the line after `-speed-wait` s (default 8). `-speed-titles N`: before that open N titles one after another,
    /// go back each time and change the sections (`-speed-rounds`, default 2).
    static func start(ui: AppUI, server: ServerConnection) {
        guard LaunchArguments.isSet("-speed") else { return }
        let gaps = Gaps()
        gaps.start()
        #if os(tvOS)
        PressClock.install()
        #endif
        Task { @MainActor in
            let wait = LaunchArguments.value("-speed-wait").flatMap(Double.init) ?? 8
            try? await Task.sleep(for: .seconds(wait))
            let startGap = gaps.take()
            var sections: [(String, Double)] = []
            if let n = LaunchArguments.value("-speed-titles").flatMap(Int.init), n > 0 {
                let all = ui.titleList.visible.compactMap { e -> String? in if case .title(let t) = e, t.available { t.id } else { nil } }
                // Spread over the catalog, always the same ones
                let step = max(1, all.count / n)
                for i in stride(from: step / 2, to: all.count, by: step).prefix(n) {
                    _ = gaps.take()
                    let count = openings.count
                    begin("title", all[i])
                    ui.path = [.library, .title(all[i])]
                    for _ in 0..<100 where openings.count == count { try? await Task.sleep(for: .milliseconds(50)) }
                    try? await Task.sleep(for: .milliseconds(700))
                    if openings.count > count { openings[count].longestGapMs = gaps.take() }
                    opening = nil
                    ui.path = [.library]
                    try? await Task.sleep(for: .milliseconds(700))
                }
                for _ in 0..<(LaunchArguments.value("-speed-rounds").flatMap(Int.init) ?? 2) {
                    for s in [AppUI.LibrarySection.movies, .series, .library, .start] {
                        _ = gaps.take()
                        ui.range = s
                        try? await Task.sleep(for: .seconds(1))
                        sections.append((s.rawValue, gaps.take()))
                    }
                }
            }
            write(ui: ui, startGap: startGap, sections: sections)
            // Presses come from outside (XCUITest, hand): write again while they arrive
            var written = focusMs.count
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if focusMs.count != written { written = focusMs.count; write(ui: ui, startGap: startGap, sections: sections) }
            }
        }
    }

    private static let launch = UUID().uuidString

    private static func write(ui: AppUI, startGap: Double, sections: [(String, Double)]) {
        func r(_ x: Double) -> JSONValue { .number((x * 10).rounded() / 10) }
        var o: [String: JSONValue] = [
            "launch": .text(launch), "at": .text(ISO8601DateFormatter().string(from: Date())),
            "label": .text(LaunchArguments.value("-speed-label") ?? ""),
            "headers": .list(headers.map { .text($0) }), "start_gap_ms": r(startGap),
            "tiles": .whole(ui.titleList.isGrouped.count),
            "focus_ms": .list(focusMs.map(r)),
            "sections": .list(sections.map { .object(["section": .text($0.0), "gap_ms": r($0.1)]) }),
            "openings": .list(openings.map { .object(["id": .text($0.id), "ms": r($0.ms), "gap_ms": r($0.longestGapMs)]) }),
        ]
        o["marks"] = .object(Dictionary(uniqueKeysWithValues: marks.map { ($0.key.rawValue, r($0.value)) }))
        guard var d = try? JSONEncoder().encode(JSONValue.object(o)) else { return }
        d.append(0x0A)
        let f = DiagnosticsRun.diagnosticsFolder().appendingPathComponent("speed.jsonl")
        if let h = try? FileHandle(forWritingTo: f) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: d)
        } else { try? d.write(to: f) }
        LaunchArguments.log("SPEED written")
    }

    /// Longest time the main thread gave no sign of life: a 5 ms beat, minus its own length
    @MainActor private final class Gaps {
        private var longest = 0.0
        private var task: Task<Void, Never>?
        func start() {
            task = Task { @MainActor [weak self] in
                var before = CACurrentMediaTime()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(5))
                    let now = CACurrentMediaTime()
                    self?.longest = max(self?.longest ?? 0, (now - before) * 1000 - 5)
                    before = now
                }
            }
        }
        func take() -> Double { defer { longest = 0 }; return longest }
    }

    #if os(tvOS)
    /// Time of the press as the system stamped it, up to the focus update and the frame showing it. A recognizer that never
    /// recognizes anything only reads the time.
    private final class PressClock: UIGestureRecognizer {
        static var pressed: TimeInterval?
        static var observer: NSObjectProtocol?

        static func install() {
            Task { @MainActor in
                while true {
                    for w in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows)
                    where !(w.gestureRecognizers ?? []).contains(where: { $0 is PressClock }) {
                        let g = PressClock()
                        g.allowedPressTypes = [UIPress.PressType.upArrow, .downArrow, .leftArrow, .rightArrow].map { NSNumber(value: $0.rawValue) }
                        g.cancelsTouchesInView = false
                        g.delaysTouchesEnded = false
                        w.addGestureRecognizer(g)
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            observer = NotificationCenter.default.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let p = pressed else { return }
                    pressed = nil
                    Speed.afterNextFrame { Speed.focusMs.append((CACurrentMediaTime() - p) * 1000) }
                }
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            Self.pressed = presses.first?.timestamp
            state = .failed
        }
    }
    #endif
    #endif
}
