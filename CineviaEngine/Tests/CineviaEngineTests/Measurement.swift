import Foundation
import Testing

/// Memory measurements (footprint, when the kernel releases freed or volatile IOSurfaces) apply to the whole process.
/// Swift Testing runs other suites in parallel in the same process (`.serialized` only applies within one suite); in the
/// full run they allocate and free memory at the same time, and the deltas no longer add up (session 37:
/// `freeVolatileUsedFixed` alone -29.7 MB, together with "memory per region" +43.6 MB; red on the runner since fc17289).
/// Started on their own they are checks: the CI runs the two suites in a step of their own, one test after the other, with
/// `CINEVIA_MEASUREMENT_TESTS=check` (.gitlab-ci.yml, `testen:engine`). In a full run on the runner they are only
/// measurements: the deviation shows up in the log as "MEASUREMENT DEVIATION" and as a known issue (task Engine 37, item 1).
///
/// Environment: `CINEVIA_MEASUREMENT_TESTS=check` always checks, `=log` never; without the variable the GitLab
/// runner (`GITLAB_CI` set) only logs, everything else checks.
enum MeasurementRun {
    static let logOnly: Bool = {
        let env = ProcessInfo.processInfo.environment
        switch env["CINEVIA_MEASUREMENT_TESTS"] {
        case "check": return false
        case "log": return true
        default: return env["GITLAB_CI"] != nil
        }
    }()

    /// macOS, machine, memory and memory pressure: so that a deviation in the log can be attributed.
    static var environment: String {
        let p = ProcessInfo.processInfo
        var model = [CChar](repeating: 0, count: 64), length = 64
        sysctlbyname("hw.model", &model, &length, nil, 0)
        var pressure: Int32 = 0, l2 = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &l2, nil, 0)
        return String(format: "%@, %@, %.0f GB, memory pressure %d", p.operatingSystemVersionString,
                      String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), Double(p.physicalMemory) / 1_073_741_824, pressure)
    }

    /// Like `#expect(condition, text)`; in log mode a deviation is only reported.
    static func check(_ condition: Bool, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard logOnly else {
            #expect(condition, Comment(rawValue: text), sourceLocation: sourceLocation)
            return
        }
        print("MEASUREMENT \(condition ? "ok" : "DEVIATION (logged only)"): \(text) [\(environment)]")
        withKnownIssue("Memory measurement on the runner, logged only", isIntermittent: true) {
            #expect(condition, Comment(rawValue: text), sourceLocation: sourceLocation)
        }
    }
}
