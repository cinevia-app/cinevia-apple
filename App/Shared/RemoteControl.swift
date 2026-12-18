import SwiftUI

// Badge "Remote control active" (task Engine 47, step 8): only in test mode, visible while someone keeps fetching
// screen images (a cockpit). Whoever sits in front of the device can thus see that someone is watching along.
// It does not exist in the customer build. Turn it off for recordings: launch argument `-fernsteuerung-plakette off`.
#if DEBUG || TESTMODE
@MainActor
@Observable
final class RemoteControlDisplay {
    static let shared = RemoteControlDisplay()
    private(set) var active = false
    @ObservationIgnored private var last: ContinuousClock.Instant?
    @ObservationIgnored private var off: Task<Void, Never>?
    @ObservationIgnored private let allowed = LaunchArguments.value("-remote-control-badge") != "off"
    /// The badge stays up for this long after the last image.
    static let tail: Duration = .seconds(10)

    /// An image was fetched. A single image (check, bug report) shows nothing; from the second one within 10 s on it
    /// counts as watching along.
    func imageFetched() {
        guard allowed else { return }
        let now = ContinuousClock.now
        defer { last = now }
        guard let last, now - last < Self.tail else { return }
        if !active { active = true }
        off?.cancel()
        off = Task { [weak self] in
            try? await Task.sleep(for: Self.tail)
            guard !Task.isCancelled else { return }
            self?.active = false
        }
    }
}

struct RemoteControlBadge: View {
    @State private var display = RemoteControlDisplay.shared

    var body: some View {
        if display.active {
            // Test mode only, hence not in the string catalog
            Label { Text(verbatim: "Remote control active") } icon: { Image(systemName: "dot.radiowaves.left.and.right") }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(.black)
                .background(Color.orange, in: Capsule())
                .padding(12)
                .allowsHitTesting(false)
                .accessibilityIdentifier("remote_control_badge")
                .transition(.opacity)
        }
    }
}
#endif
