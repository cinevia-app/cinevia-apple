import CineviaControl
import Foundation

// Deep links of the app (scheme Produkt.urlSchema, structure in CineviaControl/ViewLink.swift). The same place for
// the system (onOpenURL: Top Shelf, simctl openurl, other apps) and the control (open_link, link in get_view_image).

extension AppFacade {
    /// Link to the view currently shown. During playback from the server, the title from the current position.
    func viewLink() -> String {
        let l: ViewLink
        if ui.settings {
            l = .settings
        } else if session.playing {
            if let t = session.titleID {
                l = .play(title: t, file: session.fileID, position: engine.currentTime > 0 ? engine.currentTime.rounded() : nil)
            } else {
                l = .playback
            }
        } else {
            switch ui.path.last {
            case .server?: l = .server
            case .library?: l = .library(search: ui.titleList.search.isEmpty ? nil : ui.titleList.search)
            case .series(let k)?: l = .series(k)
            case .title(let t)?: l = .title(t)
            case nil: l = .selection
            }
        }
        return l.text(schema: Product.urlScheme, server: server.entered?.serverID)
    }

    /// Opens a deep link. Title and play set the path library > title so that Back leads there.
    /// If the link carries `server=<server_id>` of another paired server, the app switches first; if playback is
    /// running, it asks first (`confirmed` after "Switch").
    func openLink(_ link: String) async throws -> ViewState { try await openLink(link, confirmed: false) }

    func openLink(_ link: String, confirmed: Bool) async throws -> ViewState {
        guard let l = ViewLink(link, schema: Product.urlScheme) else {
            throw ControlError("invalid_request", "Link \(link) does not match (\(Product.urlScheme)://library, ://title/<id>, ://play/<id> …).", status: 400)
        }
        LaunchArguments.log("LINK \(link)")
        ui.linkConfirmation = nil
        if l.carriesServer, let target = ViewLink.server(link), let change = try linkServer(target) {
            if session.playing, !confirmed {
                ui.settings = false
                ui.linkConfirmation = LinkConfirmation(link: link, server: change.name, serverID: target)
                LaunchArguments.log("LINK confirmation: playback running, link belongs to \(change.name)")
                return viewNode()
            }
            guard await ui.switchServer(target, server: server, session: session, engine: engine) != nil else {
                throw ControlError("server_unreachable", ui.serverPicker.message ?? "Switch to \(change.name) failed.", status: 409)
            }
            LaunchArguments.log("LINK switching to \(change.name) (\(target))")
        }
        switch l {
        case .selection: return try await navigate(Navigation(display: "selection"))
        case .server: return try await navigate(Navigation(display: "server"))
        case .settings: return try await navigate(Navigation(display: "settings"))
        case .playback: return try await navigate(Navigation(display: "playback"))
        case .library(let s): return try await navigate(Navigation(display: "library", search: s ?? ""))
        case .title(let t): return try await navigate(Navigation(titleId: t))
        case .series(let k):
            guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
            ui.settings = false
            if session.playing { session.closeNow(engine: engine) }
            ui.path = [.library, .series(k)]
            await ui.titleList.loadIfNeeded(server)
            await ui.titleList.episodes(k, server)
            return viewNode()
        case .play(let t, let d, let p):
            guard server.paired else { throw ControlError("no_server", "No paired server.", status: 409) }
            var fromPoint = p
            if fromPoint == nil, case .snapshot(let s)? = try? await server.progress(t), !s.watched, s.position > 5 { fromPoint = s.position }
            ui.settings = false
            ui.path = [.library, .title(t)]
            _ = try await start(PlaybackRequest(source: .title(id: t, file: d), position: fromPoint, autoplay: true))
            return viewNode()
        }
    }

    /// The paired server for `server=<id>` if it is not the registered one; nil for the registered one. Unknown:
    /// 404 (the link belongs to a server that is not paired here, e.g. after removal)
    private func linkServer(_ id: String) throws -> ServerConnection.Registered? {
        if let e = server.entered, e.serverID == id || e.key == id { return nil }
        guard let w = server.pairedEntry(id) else {
            throw ControlError("not_found", "The link belongs to server \(id), which is not paired here.", status: 404)
        }
        return w
    }

    /// Answer the confirmation: "Switch" ends playback and opens the link on the other server
    func answerLinkConfirmation(shouldSwitch: Bool, _ wasShown: LinkConfirmation? = nil) async throws {
        guard let r = wasShown ?? ui.linkConfirmation else { return }
        ui.linkConfirmation = nil
        if shouldSwitch { _ = try await openLink(r.link, confirmed: true) }
    }
}

/// Deep link to another server during playback: "Switch to <server>? Playback will end."
struct LinkConfirmation: Equatable {
    var link: String
    var server: String
    var serverID: String
}
