import CineviaProtocol
import CineviaControl
import Foundation

/// The server's update channel as seen by the app. The channel is a setting of the server
/// (`updateChannel`); the app does not set it and has none of its own (app updates come via the App Store).
///
/// Since Cinevia 1.0 nothing is built in (no host, no project, no fingerprint): anyone who wants to trust their
/// server's channel via the app sets the fingerprint of its certificate (SPKI SHA-256, Base64) per device
/// (`set_update_channel`, stored; `reset` removes it). `confirm_on_server` stores exactly this
/// value on the server (`PUT /update/channel/trust`); the server itself checks that its channel presents it.
enum ChannelDefault {
    /// No built-in fingerprint (formerly the one of the internal GitLab)
    static let fixed: String? = nil
    static let key = "app.channel_fingerprint"

    enum Source: String { case fixed, isSet, missing }

    /// Set per device takes precedence over built-in
    static func fingerprint(_ d: UserDefaults = .standard) -> (value: String?, source: Source) {
        if let g = d.string(forKey: key), valid(g) { return (g, .isSet) }
        if let f = fixed { return (f, .fixed) }
        return (nil, .missing)
    }

    /// SHA-256 as Base64: 44 characters, 32 bytes
    static func valid(_ f: String) -> Bool {
        Data(base64Encoded: f.trimmingCharacters(in: .whitespaces))?.count == 32
    }

    /// A channel qualifies if it is reachable via https (trust depends on the fingerprint that was set)
    static func isPreset(_ channel: String?) -> Bool {
        guard let k = channel, let u = URLComponents(string: k) else { return false }
        return u.scheme == "https" && u.host != nil
    }

    /// Project in the server's channel (GitLab path before "/-/"), e.g. "root/cinevia" from
    /// .../<group>/<project>/-/releases/…/releases.json; nil without a GitLab path
    static func project(fromChannel channel: String?) -> String? {
        guard let k = channel, let u = URLComponents(string: k), let r = u.path.range(of: "/-/") else { return nil }
        let p = u.path[..<r.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return p.isEmpty ? nil : p
    }

    static func defaultsJSON(_ d: UserDefaults = .standard) -> [String: JSONValue] {
        let f = fingerprint(d)
        return ["default": .null,
                "fingerprint": f.value.map(JSONValue.text) ?? .null, "fingerprint_source": .text(f.source.rawValue),
                "fingerprint_fixed": fixed.map(JSONValue.text) ?? .null]
    }
}

extension AppFacade {
    /// `get_update_channel`: preset and fingerprint of the app; with a paired server and the manage right also
    /// its channel, trust and the certificate the channel currently presents (`GET /update/channel/certificate`)
    func updateChannel() async -> JSONValue {
        var o = ChannelDefault.defaultsJSON()
        guard server.paired, let c = server.client else {
            o["snapshot"] = .text("no_server")
            return .object(o)
        }
        let l = ui.serverPage
        await l.loadUpdate(server)
        guard let a = l.update else {
            o["snapshot"] = .text(l.updateStatus.rawValue)
            return .object(o)
        }
        o["snapshot"] = .text("present")
        o["server_channel"] = a.channel.map(JSONValue.text) ?? .null
        o["channel_is_default"] = .bool(ChannelDefault.isPreset(a.channel))
        // Only a hint: the server gets its releases from its project, the app's preset stays
        o["server_channel_project"] = ChannelDefault.project(fromChannel: a.channel).map(JSONValue.text) ?? .null
        if let v = a.channelTrust {
            o["channel_trust"] = .object(["kind": .text(v.kind.rawValue), "source": .text(v.source.rawValue),
                                            "fingerprint": v.fingerprint.map(JSONValue.text) ?? .null])
        } else {
            o["channel_trust"] = .null
        }
        guard a.channel != nil else { return .object(o) }
        do {
            let z = try await c.json(ChannelCertificate.self, "GET", "/update/channel/certificate")
            o["certificate"] = .object(["computer": .text(z.computer), "port": .whole(z.port), "fingerprint": .text(z.fingerprint),
                                       "self_signed": .bool(z.selfSigned), "system_trusted": .bool(z.systemTrusted),
                                       "trusted": .bool(z.trusted), "valid_until": z.validUntil.map(JSONValue.text) ?? .null])
            let f = ChannelDefault.fingerprint().value
            o["matches"] = f.map { .bool($0 == z.fingerprint) } ?? .null
        } catch let f as ControlError {
            o["certificate_error"] = .text("\(f.code): \(f.message)")
        } catch {
            o["certificate_error"] = .text(ErrorText.display(error))
        }
        return .object(o)
    }

    /// `set_update_channel`: set or remove this device's fingerprint (then the built-in one applies again);
    /// `confirm_on_server` stores it on the server as trust for its channel (`PUT /update/channel/trust`),
    /// only if the channel is the preset and its certificate presents exactly this key
    func setUpdateChannel(fingerprint: String?, reset: Bool, confirmOnServer: Bool) async throws -> JSONValue {
        let d = UserDefaults.standard
        if reset { d.removeObject(forKey: ChannelDefault.key) }
        if let f = fingerprint?.trimmingCharacters(in: .whitespaces) {
            guard ChannelDefault.valid(f) else {
                throw ControlError("invalid_request", "fingerprint: SPKI SHA-256 as Base64 (44 characters).", status: 400)
            }
            d.set(f, forKey: ChannelDefault.key)
            LaunchArguments.log("CHANNEL fingerprint set")
        }
        if confirmOnServer {
            guard let f = ChannelDefault.fingerprint(d).value else {
                throw ControlError("fingerprint_missing", "No fingerprint set in the app (update_channel_set with fingerprint).", status: 409)
            }
            guard server.paired, let c = server.client else { throw ControlError("no_server", "No paired server.", status: 409) }
            guard server.canManage != false else {
                throw ControlError("no_permission", "Channel trust requires the manage right of the app's access grant.", status: 403)
            }
            let l = ui.serverPage
            await l.loadUpdate(server)
            guard let a = l.update, a.channel != nil else {
                throw ControlError("no_update", "The server has no update channel.", status: 409)
            }
            guard ChannelDefault.isPreset(a.channel) else {
                throw ControlError("channel_not_default", "The server's channel is not an https address.", status: 409)
            }
            // The server itself checks that the channel presents exactly this key (409 channel_fingerprint_mismatch)
            let new = try await c.json(Update.self, "PUT", "/update/channel/trust", body: ChannelTrustSet(fingerprint: f))
            l.update = new
            LaunchArguments.log("CHANNEL trust confirmed on the server")
        }
        return await updateChannel()
    }
}
