import AVFoundation
import CineviaProtocol
import Foundation
import Network
import VideoToolbox
#if os(tvOS)
import AVKit
#endif

/// What this device can say about itself for the performance check and the playback log. The strength of the Wi-Fi signal and
/// what HDMI really carries are not readable on tvOS; what is unknown stays nil.
@MainActor
final class DeviceStatus {
    static let shared = DeviceStatus()

    private let monitor = NWPathMonitor()
    private init() { monitor.start(queue: DispatchQueue(label: "device-path")) }

    func current(away: Bool, matchFrameRate: Bool) -> PlayerStatus {
        let p = monitor.currentPath
        var s = PlayerStatus(model: DeviceModel.model, system: DeviceModel.system, link: Self.link(p), away: away)
        if #available(tvOS 26, iOS 26, macOS 26, *), p.status == .satisfied { s.linkQuality = Self.quality(p.linkQuality) }
        s.thermal = Self.thermal(ProcessInfo.processInfo.thermalState)
        s.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        s.decodes4K = Self.decodes4K
        s.hdr = HDRCapability.value
        #if os(tvOS)
        // Both switches are needed: the one of the app and the one of the system
        s.matchesFrameRate = matchFrameRate ? DisplayMode.shared.isMatchingAllowed : false
        #endif
        #if !os(macOS)
        let a = AVAudioSession.sharedInstance()
        s.audioOutput = a.currentRoute.outputs.first?.portType.rawValue
        s.audioChannels = a.maximumOutputNumberOfChannels
        #if os(tvOS)
        // No output at all: the TV is off. Then the system says "does not match" whatever the setting is
        if s.audioOutput == nil, s.matchesFrameRate == false, matchFrameRate { s.matchesFrameRate = nil }
        #endif
        #endif
        return s
    }

    private static func link(_ p: NWPath) -> PlayerStatus.Link? {
        guard p.status == .satisfied else { return nil }
        // The system lists the interface it prefers first
        return switch p.availableInterfaces.first(where: { p.usesInterfaceType($0.type) })?.type {
        case .wiredEthernet: .wired
        case .wifi: .wifi
        case .cellular: .cellular
        default: .other
        }
    }

    @available(tvOS 26, iOS 26, macOS 26, *)
    private static func quality(_ q: NWPath.LinkQuality) -> String? {
        switch q {
        case .good: "good"
        case .moderate: "moderate"
        case .minimal: "minimal"
        default: nil
        }
    }

    static func thermal(_ t: ProcessInfo.ThermalState) -> String {
        switch t {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "fair"
        }
    }

    /// Apple TV HD (AppleTV5,3) has no 4K output; everything else the app runs on decodes 4K if it decodes HEVC in hardware.
    static let decodes4K: Bool? = {
        #if targetEnvironment(simulator)
        return nil
        #else
        return DeviceModel.model != "AppleTV5,3" && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        #endif
    }()
}
