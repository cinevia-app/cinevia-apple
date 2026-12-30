#if os(iOS) && (DEBUG || TESTMODE)
import CineviaControl
import CineviaProtocol
import Foundation

/// Trial of the remote without anyone touching the device (Debug and Release test only): `-remote-trial <name>` pairs
/// with the first Apple TV found (the code is put into tmp/remote-code from outside), opens the card, presses pause and
/// play 15 times each through the same path as the buttons and writes tmp/remote-trial.txt.
@MainActor
enum RemoteTrial {
    static func run(_ remote: RemoteHandset) {
        guard let name = LaunchArguments.value("-remote-trial") else { return }
        let folder = FileManager.default.temporaryDirectory
        let codeFile = folder.appendingPathComponent("remote-code"), result = folder.appendingPathComponent("remote-trial.txt")
        try? FileManager.default.removeItem(at: codeFile)
        var lines: [String] = []
        func note(_ s: String) {
            lines.append(s)
            try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: result, options: .atomic)
        }
        func until(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds * 10) {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return condition()
        }
        Task {
            note("started")
            // Also without a paired media server
            remote.start()
            // Once more from the beginning, to look at the pairing itself
            if LaunchArguments.value("-remote-trial-fresh") != nil, let id = remote.current?.id { remote.forget(id) }
            note("paired before \(remote.current != nil)")
            if remote.current == nil {
                guard await until(25, { remote.unpaired.contains { $0.platform == "tvos" } }),
                      let d = remote.unpaired.first(where: { $0.platform == "tvos" }) else { return note("no Apple TV found") }
                note("found \(d.name)")
                try? await Task.sleep(for: .seconds(4))
                await remote.pair(d)
                note("code requested \(remote.message ?? "")")
                guard await until(60, { FileManager.default.fileExists(atPath: codeFile.path) }),
                      let code = try? String(contentsOf: codeFile, encoding: .utf8) else { return note("no code") }
                await remote.confirm(code.trimmingCharacters(in: .whitespacesAndNewlines), name: name)
                try? FileManager.default.removeItem(at: codeFile)
                note("paired \(remote.current?.name ?? "no") \(remote.message ?? "")")
            }
            remote.open()
            guard await until(20, { remote.state?.status == .playing }) else { return note("nothing playing \(remote.message ?? "")") }
            var times: [String: [Double]] = [:]
            var wrong = 0
            for i in 0..<30 {
                let c: DeviceCommand = i % 2 == 0 ? .pause : .next
                let t = ContinuousClock.now
                await remote.send(ControlCommand(command: c))
                let d = ContinuousClock.now - t
                times[c.rawValue, default: []].append(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
                if remote.state?.status != (c == .pause ? .paused : .playing) || remote.message != nil { wrong += 1 }
                try? await Task.sleep(for: .milliseconds(700))
            }
            for (k, l) in times.sorted(by: { $0.key < $1.key }) {
                let o = l.sorted()
                note(String(format: "%@ n=%d median %.0f ms, max %.0f ms", k, o.count, o[o.count / 2], o[o.count - 1]))
            }
            note("wrong \(wrong)")
            await remote.whatWasThat()
            note("what was that: position \(Int(remote.state?.position ?? -1)) subtitles \(remote.state?.subtitleTrack ?? -1) \(remote.message ?? "")")
            // Subtitles have to be back to what they were before
            try? await Task.sleep(for: .seconds(24))
            note("subtitles afterwards \(remote.state?.subtitleTrack ?? -1)")
            remote.putAway()
            note("put away, open \(remote.isOpen), available \(remote.available?.name ?? "no")")
            try? await Task.sleep(for: .seconds(10))
            remote.open()
            note("picked up, open \(remote.isOpen)")
            note("done")
        }
    }
}
#endif
