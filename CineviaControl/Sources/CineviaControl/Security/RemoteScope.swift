import CineviaMCP
import CineviaProtocol

/// What a paired remote control (role `remote`) may do: playback and nothing else. No server maintenance, no settings,
/// no log, no screenshots, no addresses from outside, except an invitation, which the person confirms on this device.
public enum RemoteScope {
    public static let tools: Set<String> = [
        "get_state", "start_playback", "control_playback", "select_audio_track", "select_subtitles", "list_tracks",
        "list_chapters", "get_next_episode", "control_next_episode", "get_sleep_timer", "set_sleep_timer", "renew_token",
    ]

    /// Arguments that would open a source outside the library
    static let forbiddenArguments = ["address", "playlist"]

    static func allows(_ tool: String, _ arguments: JSONValue) -> Bool {
        // An invitation handed over from the iPhone: this device only asks "Connect to …?"; every other link stays closed
        if tool == "open_link" { return arguments["url"]?.text.flatMap(InvitationLink.init(url:)) != nil }
        return tools.contains(tool) && !forbiddenArguments.contains { arguments[$0].map { !$0.isZero } ?? false }
    }
}
