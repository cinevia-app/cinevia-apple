import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Identification of a title on the detail page: status, evidence, candidates from GET /review, last check.
// Confirming (PUT /titles/{id}/identity {status: confirmed}) and choosing a candidate ({tmdb_id} or {wikidata_id};
// the server fetches the data and turns it into a suggestion with new evidence) need the permission `maintain`.
// Chapters of a version: GET /files/{id}/chapters.

extension ServerConnection {
    /// Maintenance buttons: nil while `GET /me` is pending (do not show the buttons yet); otherwise per permissions. In
    /// the fallback without any information (old server, older pairing, no `-server-permissions`) show them; the server then
    /// answers with 403.
    var canMaintain: Bool? {
        if permissionsSource == .unknown { return nil }
        return entered?.permissions.map { $0.contains("maintain") } ?? true
    }

    /// Response of GET /files/{id}/chapters
    struct ChapterList: Decodable { var items: [CineviaProtocol.ChapterInfo] }

    /// nil: the server does not know the endpoint or has no chapters
    func chapters(_ file: String) async -> [CineviaProtocol.ChapterInfo]? {
        guard paired, let c = client else { return nil }
        // 503 file_moving: retry after the server's delay (FileMotion.swift)
        let path = "/files/\(Self.pathComponent(file))/chapters"
        return try? await Self.withMotion(method: "chapters", file: file) {
            try await c.json(ChapterList.self, "GET", path).items
        }
    }

    /// GET /review; with `title` only for these titles (server from 870f295; older ones ignore the filter)
    func reviewList(after: Cursor?, title: [String] = []) async throws -> ReviewList {
        guard paired, let c = client else { throw ControlError("no_server", "No paired server.") }
        var query = [URLQueryItem(name: "limit", value: "500")]
        if let after { query.append(URLQueryItem(name: "after", value: after)) }
        query += title.map { URLQueryItem(name: "title", value: $0) }
        return try await c.json(ReviewList.self, "GET", "/review", query: query)
    }

    /// POST /review/duplicates (server from 61e8c76): merge or keep separate, permission `maintain`
    func duplicatesDecide(_ title: [String], _ choice: DuplicatesDecision.Choice) async throws -> DuplicatesResult {
        guard paired, let c = client else { throw ControlError("no_server", "No paired server.") }
        let body = try JSONEncoder().encode(DuplicatesDecision(title: title, decision: choice))
        do {
            let a = try await c.sendMessage("POST", "/review/duplicates", body: body)
            return try JSONDecoder().decode(DuplicatesResult.self, from: a.data)
        } catch let f as ControlError where f.status == 403 {
            rememberPermissions(without: "maintain")
            throw ControlError("no_access", "The access grant lacks the maintain permission (\(f.message)).", status: 403)
        }
    }

    /// PUT /titles/{id}/identity with a subset of the fields (only what is sent changes; `null` deletes)
    func identitySet(_ title: String, _ change: IdentityChange) async throws -> Identity {
        guard paired, let c = client else { throw ControlError("no_server", "No paired server.") }
        let body = try JSONEncoder().encode(change)
        do {
            let a = try await c.sendMessage("PUT", "/titles/\(Self.pathComponent(title))/identity", body: body)
            return try JSONDecoder().decode(Identity.self, from: a.data)
        } catch let f as ControlError where f.status == 403 {
            rememberPermissions(without: "maintain")
            throw ControlError("no_access", "The access grant lacks the maintain permission (\(f.message)).", status: 403)
        }
    }
}

/// Check list entries per title (reason, candidates). The detail page asks `GET /check?title=<id>` for its title; a
/// server without the filter returns the whole list, then the store loads all pages once (as before).
@Observable @MainActor
final class ChecklistStore {
    private(set) var items: [String: CheckItem] = [:]
    /// Same movies per title (`ReviewList.duplicates`, server from 61e8c76): groups that contain the title
    private(set) var same: [String: [Duplicates]] = [:]
    /// Titles for which a response is available (also: nothing to check)
    private(set) var loadedFor: Set<String> = []
    /// Whole list loaded (fallback for servers without `title=`)
    private(set) var isFullyLoaded = false
    /// Server does not filter by title (detected by foreign entries in the response)
    private(set) var unfiltered = false
    private(set) var message: String?
    /// Requests to the server (for control and measurement)
    private(set) var requests = 0
    @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]

    func empty() {
        running.values.forEach { $0.cancel() }
        running = [:]
        items = [:]
        same = [:]
        loadedFor = []
        isFullyLoaded = false
        unfiltered = false
        message = nil
    }

    func item(_ title: String) -> CheckItem? { items[title] }

    func duplicates(_ title: String) -> [Duplicates] { same[title] ?? [] }

    func loaded(_ title: String) -> Bool { isFullyLoaded || loadedFor.contains(title) }

    func loadIfNeeded(_ server: ServerConnection, title: String) async {
        if loaded(title) { return }
        let key = unfiltered ? "*" : title
        if running[key] == nil {
            running[key] = Task {
                defer { running[key] = nil }
                do {
                    if !unfiltered {
                        requests += 1
                        let p = try await server.reviewList(after: nil, title: [title])
                        if p.items.allSatisfy({ $0.title.id == title }) {
                            // Only assign what has changed: an identical response (follow-up after the event of the
                            // own change) would otherwise redraw the candidates, right when the user presses on
                            for e in p.items where items[e.title.id] != e { items[e.title.id] = e }
                            if p.items.isEmpty, items[title] != nil { items[title] = nil }
                            let g = (p.duplicates ?? []).filter { $0.title.contains { $0.id == title } }
                            if same[title] ?? [] != g { same[title] = g }
                            loadedFor.insert(title)
                            message = nil
                            return
                        }
                        unfiltered = true
                    }
                    try await loadFull(server)
                } catch {
                    message = ErrorText.display(error)
                    loadedFor.insert(title)
                }
            }
        }
        await running[key]?.value
    }

    private func loadFull(_ server: ServerConnection) async throws {
        var all: [String: CheckItem] = [:], groups: [String: [Duplicates]] = [:]
        var after: Cursor?
        var pages = 0
        repeat {
            requests += 1
            let p = try await server.reviewList(after: after)
            for e in p.items { all[e.title.id] = e }
            if pages == 0 {
                for g in p.duplicates ?? [] { for t in g.title { groups[t.id, default: []].append(g) } }
            }
            after = p.next
            pages += 1
        } while after != nil && pages < 20
        items = all
        same = groups
        isFullyLoaded = true
        message = nil
    }

    /// After a change: entry gone; the detail page asks again the next time it opens (new candidates)
    func forget(_ title: String) {
        items[title] = nil
        same[title] = nil
        loadedFor.remove(title)
    }

    /// Ask again for an open page but keep the old entry until the response arrives: if the candidate rows disappear
    /// briefly ("loading"), tvOS moves the focus elsewhere and a press on the remote at that moment is lost (Engine 34:
    /// "Undo" shortly after choosing, during the event follow-up 0.8 s after the own change). For `MatchingFollowUp`;
    /// the own change itself uses `forget`.
    func refresh(_ server: ServerConnection, title: String) async {
        // Server without `title=` (whole list loaded): only forget as before, do not reload the whole list per event
        if isFullyLoaded { return forget(title) }
        loadedFor.remove(title)
        await loadIfNeeded(server, title: title)
    }
}

/// An own change of the identification: state before and after. "Undo" sends only what differs (IDs, title, year,
/// type, series, status); the server recomputes the evidence. If someone else changes the title afterwards
/// (`match.changed` with a different state), the step expires: Undo would also revert their change.
struct MatchingStep {
    let before: Identity
    let previousKind: TitleKind
    let after: Identity
    let kindAfter: TitleKind
    /// What was changed (for the notice after reverting)
    let text: String

    /// Change that turns `after` back into `before`
    var reverseChange: IdentityChange {
        var a = IdentityChange()
        if before.tmdbId != after.tmdbId { a.tmdbId = before.tmdbId.map { .set($0) } ?? .delete }
        if before.wikidataId != after.wikidataId { a.wikidataId = before.wikidataId.map { .set($0) } ?? .delete }
        if before.title != after.title { a.title = before.title }
        if before.originalTitle != after.originalTitle { a.originalTitle = before.originalTitle.map { .set($0) } ?? .delete }
        if before.year != after.year { a.year = before.year.map { .set($0) } ?? .delete }
        if previousKind != kindAfter { a.kind = previousKind }
        if before.series != after.series { a.series = before.series.map { .set($0) } ?? .delete }
        if before.status != after.status || before.locked != after.locked { a.status = before.status }
        // A locked title only changes with locked: false; if it was confirmed before, status confirmed locks it again
        if after.locked, !(before.locked && before.status == .confirmed) { a.locked = false }
        return a
    }
}

/// Input of the "Change Identification" form: search term (title), year, movie or episode with series, season, episode.
/// Everything as text as in the fields; `change` validates it and builds the PUT from it.
struct MatchingInput: Equatable {
    var title = ""
    var year = ""
    var episode = false
    var series = ""
    var season = ""
    var number = ""

    init() {}

    init(_ i: Identity, kind: TitleKind) {
        title = i.series?.episodeTitle ?? i.title
        year = i.year.map(String.init) ?? ""
        episode = kind == .episode || i.series != nil
        series = i.series?.title ?? ""
        season = i.series.map { String($0.season) } ?? ""
        number = i.series.map { String($0.episode) } ?? ""
    }

    /// The PUT or an error text for the form. Old IDs (TMDB, Wikidata) are dropped: the server matches via a known ID,
    /// not via the search text, and a wrong ID is usually the reason for the change. Status suggestion (user input,
    /// not yet confirmed), unlocked.
    func change(before: Identity, kind: TitleKind) -> Result<IdentityChange, MatchingInput.Problem> {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .failure(.init(String(localized: "Please enter a title."))) }
        var a = IdentityChange(title: t, status: .suggestion)
        let j = year.trimmingCharacters(in: .whitespaces)
        if j.isEmpty {
            if before.year != nil { a.year = .delete }
        } else {
            guard let n = Int(j), (1870...2100).contains(n) else {
                return .failure(.init(String(localized: "The year must be between 1870 and 2100.")))
            }
            a.year = .set(n)
        }
        if before.tmdbId != nil { a.tmdbId = .delete }
        if before.wikidataId != nil { a.wikidataId = .delete }
        if episode {
            let s = series.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { return .failure(.init(String(localized: "Please enter the name of the series."))) }
            guard let st = Int(season.trimmingCharacters(in: .whitespaces)), st >= 0,
                  let f = Int(number.trimmingCharacters(in: .whitespaces)), f >= 1 else {
                return .failure(.init(String(localized: "Enter season and episode as numbers (episode from 1).")))
            }
            // Episodes carry their episode title in the series; the episode's title is the search term
            a.series = .set(SeriesReference(title: s, season: st, episode: f, episodeTitle: t == s ? nil : t))
            a.kind = .episode
        } else {
            if before.series != nil { a.series = .delete }
            if kind != .movie { a.kind = .movie }
        }
        if before.locked { a.locked = false }
        return .success(a)
    }

    struct Problem: Error, Equatable {
        let text: String
        init(_ text: String) { self.text = text }
    }
}

extension TitleState {
    /// Confirm the identification; then reload the title
    @discardableResult
    func confirm(_ server: ServerConnection, ui: AppUI) async -> Bool {
        await change(server, ui: ui, IdentityChange(status: .confirmed), text: String(localized: "Identification confirmed"))
    }

    /// Apply a candidate: the server fetches the data and sets a suggestion with new evidence
    @discardableResult
    func choose(_ k: CheckItem.Candidate, _ server: ServerConnection, ui: AppUI) async -> Bool {
        var a = IdentityChange()
        if let t = k.tmdbId { a.tmdbId = .set(t) } else if let w = k.wikidataId { a.wikidataId = .set(w) } else { return false }
        if title?.identity.locked == true { a.locked = false }
        return await change(server, ui: ui, a, text: String(localized: "Candidate \(k.title) applied (suggestion)"))
    }

    /// Open the "Change Identification" form, prefilled with the state of the title
    func openEditor() {
        guard let t = title else { return }
        matchingInput = MatchingInput(t.identity, kind: t.kind)
        matchingInputError = nil
        isChangeMatchingOpen = true
    }

    /// Submit the "Change Identification" form (`matchingInput`). Errors go to `matchingInputError` and the form then
    /// stays open; nil means sent.
    @discardableResult
    func applyChange(_ server: ServerConnection, ui: AppUI) async -> String? {
        let e = matchingInput
        guard let t = title else { return String(localized: "The title has not loaded yet.") }
        switch e.change(before: t.identity, kind: t.kind) {
        case .failure(let f):
            matchingInputError = f.text
            return f.text
        case .success(let a):
            matchingInputError = nil
            let text = e.episode
                ? String(localized: "Set as an episode of \(e.series.trimmingCharacters(in: .whitespaces)) (suggestion)")
                : String(localized: "Search term \(e.title.trimmingCharacters(in: .whitespaces)) set (suggestion)")
            let ok = await change(server, ui: ui, a, text: text)
            guard ok else { matchingInputError = matchingNotice; return matchingNotice }
            isChangeMatchingOpen = false
            matchingAwaitsSync = true
            return nil
        }
    }

    /// Revert the last own change
    func undo(_ server: ServerConnection, ui: AppUI) async {
        guard let r = matchingUndo else { return }
        let ok = await change(server, ui: ui, r.reverseChange, text: String(localized: "Reverted: \(r.text)"),
                               remember: false)
        if ok {
            matchingUndo = nil
            matchingAwaitsSync = false
        }
    }

    @discardableResult
    private func change(_ server: ServerConnection, ui: AppUI, _ a: IdentityChange, text: String,
                         remember: Bool = true) async -> Bool {
        let before = title.map { ($0.identity, $0.kind) }
        isMatchingBusy = true
        matchingNotice = nil
        defer { isMatchingBusy = false }
        do {
            let i = try await server.identitySet(id, a)
            matchingNotice = "\(text): \(MatchingSection.status(i))"
            // Fetch title and check list fresh while the candidate rows stay in place (`refresh`), and only then
            // show and unlock "Undo", all in one step: afterwards the page no longer changes because of the own
            // change. Previously the rows disappeared (`forget`) and came back after "Undo"; tvOS moved the focus far
            // away (an audio track), and under load it did not come back within two seconds, or the list was still
            // scrolling while "Undo" was pressed and the press was lost (offen.md 1p (6), 1q).
            let loaded = await reload(server)
            await ui.reviewList.refresh(server, title: id)
            await ui.reviewList.loadIfNeeded(server, title: id)
            if remember, let (vi, va) = before {
                // If the title could not be reloaded, `title` is the previous state: then the server's response applies
                matchingUndo = MatchingStep(before: vi, previousKind: va, after: loaded ? title?.identity ?? i : i,
                                                          kindAfter: title?.kind ?? va, text: text)
            }
            isMatchingBusy = false
            ownChangeAt = Date()
            // Library, search and images as after the event (which follows from the server and is coalesced here)
            ui.matchingChanged([id], server: server, from: "self")
            LaunchArguments.log("MATCHING \(id): \(text) -> \(i.status.rawValue)")
            return true
        } catch {
            matchingNotice = ErrorText.display(error)
            LaunchArguments.log("MATCHING \(id) failed: \(matchingNotice ?? "")")
            return false
        }
    }

    /// After `match.changed`: an own change can only be reverted as long as nobody else has changed the
    /// title
    func changedExternally() {
        guard let r = matchingUndo, let i = title?.identity else { return }
        if i.status != r.after.status || i.tmdbId != r.after.tmdbId || i.wikidataId != r.after.wikidataId
            || i.title != r.after.title || i.year != r.after.year || i.series != r.after.series {
            matchingUndo = nil
        }
    }
}

/// Apply identification changes (own ones and `match.changed` from the server) in batches. After a scan the
/// lookup sends many events in a row: title, check list and images batched after `distance`, the library (whole
/// catalog or the current search) then at most once per `listInterval`; after an own change immediately.
@MainActor
final class MatchingFollowUp {
    static var distance: Duration = .milliseconds(800)
    static var listInterval: TimeInterval = 10
    private var pending = Set<String>()
    private var itself = false
    private var collector: Task<Void, Never>?
    private var listScheduled: Task<Void, Never>?
    private var lastList: Date?
    /// Numbers for control (`diagnose` match): events, runs, library reloads, last
    private(set) var events = 0
    private(set) var runs = 0
    private(set) var listen = 0
    private(set) var last: [String] = []

    func report(_ ids: [String], from: String, details: @escaping @MainActor (Set<String>) async -> Void,
               list: @escaping @MainActor () async -> Void) {
        if from == "event" { events += 1 } else { itself = true }
        pending.formUnion(ids)
        guard collector == nil else { return }
        collector = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.distance)
            guard let self else { return }
            let ids = self.pending, immediately = self.itself
            self.pending = []
            self.itself = false
            self.collector = nil
            self.runs += 1
            self.last = ids.sorted()
            await details(ids)
            let since = self.lastList.map { Date().timeIntervalSince($0) } ?? .infinity
            if immediately || since >= Self.listInterval {
                self.listScheduled?.cancel()
                self.listScheduled = nil
                self.lastList = Date()
                self.listen += 1
                await list()
            } else if self.listScheduled == nil {
                self.listScheduled = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(Self.listInterval - since))
                    guard let self, !Task.isCancelled else { return }
                    self.listScheduled = nil
                    self.lastList = Date()
                    self.listen += 1
                    await list()
                }
            }
        }
    }

    var snapshot: JSONValue {
        .object(["events": .whole(events), "runs": .whole(runs), "library_new": .whole(listen),
                 "last": .list(last.map { .text($0) })])
    }
}

extension AppUI {
    /// An identification has changed (own change or `match.changed` from the server, e.g. from another device
    /// or the lookup): refresh open titles, their check list, poster and background, then library and search,
    /// without a restart.
    /// For this long after an own change the follow-up skips title and check list of this title
    static let ownFreshness: TimeInterval = 3

    func matchingChanged(_ ids: [String], server: ServerConnection, from: String) {
        if from == "event" { LaunchArguments.log("MATCHING event \(ids.joined(separator: ","))") }
        matchingFollowUp.report(ids, from: from, details: { [weak self] ids in
            guard let self else { return }
            for id in ids {
                self.poster.matchingChanged(id, server)
                self.backdrop.matchingChanged(id, server)
                guard let st = self.openTitleStates[id] else { self.reviewList.forget(id); continue }
                // Just changed by us: `change` has already fetched title and check list fresh. A second load 0.8 s
                // later (own notice and server event) redrew the page exactly when "Undo" is pressed next: on the
                // Apple TV the press was lost or the focus jumped back (Engine 34)
                if let t = st.ownChangeAt, Date().timeIntervalSince(t) < Self.ownFreshness { continue }
                if st.title != nil {
                    await st.reload(server)
                    st.changedExternally()
                }
                // Open page: refresh in place (candidate rows stay, and so does the focus), otherwise forget
                if case .title(let open)? = self.path.last, open == id {
                    await self.reviewList.refresh(server, title: id)
                } else {
                    self.reviewList.forget(id)
                }
            }
        }, list: { [weak self] in
            guard let self else { return }
            self.titleList.markCatalogStale()
            await self.titleList.load(server, new: true)
        })
    }

    /// Merge same movies or keep them separate; then reload check list, title and catalog. False when the server
    /// refused (the notice then carries the error).
    @discardableResult
    func sameDecide(_ g: Duplicates, _ choice: DuplicatesDecision.Choice, server: ServerConnection, snapshot: TitleState) async -> Bool {
        snapshot.isMatchingBusy = true
        defer { snapshot.isMatchingBusy = false }
        let ids = g.title.map(\.id)
        do {
            let e = try await server.duplicatesDecide(ids, choice)
            ids.forEach { reviewList.forget($0) }
            if choice == .consolidate {
                let remains = e.remains ?? ids[0], method = e.removed ?? ids.filter { $0 != remains }
                print("SAME merged: \(ids.joined(separator: "+")) -> \(remains), removed \(method.joined(separator: ","))")
                titlesMerged(remains: remains, removed: method)
                let b = titleState(remains)
                b.matchingNotice = String(localized: "Merged: \(ids.count) titles, \(remains) stays with all versions")
                await b.reload(server)
                await b.loadChapters(server)
                await reviewList.loadIfNeeded(server, title: remains)
                titleList.markCatalogStale()
                await titleList.load(server, new: true)
            } else {
                print("SAME kept separate: \(ids.joined(separator: "+"))")
                snapshot.matchingNotice = String(localized: "Kept separate: will no longer be suggested as the same movie")
                await snapshot.reload(server)
                await reviewList.loadIfNeeded(server, title: snapshot.id)
            }
            return true
        } catch {
            snapshot.matchingNotice = ErrorText.display(error)
            return false
        }
    }
}

extension Duplicates {
    /// ID for control: the title IDs joined with "+"
    var key: String { title.map(\.id).joined(separator: "+") }
}

/// Status with source, reason, evidence, candidates (best first), same movies, confirm, change (search term, year,
/// movie or episode), undo, last check. Buttons only with the maintain permission (or when it is unknown).
/// IDs: `matching_status:<status>`, `matching_origin`, `candidate:<n>`, `candidates_none`, `matching_confirm`,
/// `matching_change`, `matching_undo`, `matching_working`, `matching_reconcile`; same movies
/// `same:<a+b>` (group), `same_merge:<a+b>`, `same_separate:<a+b>`. After a change the focus moves
/// to "Undo" (tvOS, Mac keyboard): the pressed button often disappears (confirmed, chosen).
struct MatchingSection: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let snapshot: TitleState
    let title: Title
    let focus: FocusState<String?>.Binding
    /// List of the detail page: scroll to the target row before focusing after an own change (tvOS, see `setFocus`)
    var scroll: ScrollViewProxy?

    /// While an own change is being sent to the server, the buttons are disabled. Not on tvOS: a disabled button loses
    /// the focus, and with the whole section disabled it lands far away (evidence, audio tracks); from there it does not
    /// find its way back under load. There the buttons stay focusable and have no effect in the meantime (`running`);
    /// the row "Sending to the server …" shows it.
    #if os(tvOS)
    static let locksCurrent = false
    #else
    static let locksCurrent = true
    #endif

    private var isBlocking: Bool {
        #if os(tvOS)
        false
        #else
        snapshot.isMatchingBusy
        #endif
    }

    var body: some View {
        let i = title.identity
        let pl = ui.reviewList
        let p = pl.item(title.id)
        let may = server.canMaintain == true
        let waiting = server.canMaintain == nil
        Section {
            LabeledContent("Status") { Text(Self.status(i)).identifier("matching_status:\(i.status.rawValue)") }
            if let h = i.origin {
                LabeledContent("Source") { Text(Self.origin(h)) }.identifier("matching_origin")
            }
            if let p { Text(p.reasonDisplay).font(.caption).foregroundStyle(.secondaryText) }
            ForEach(Array(i.evidence.enumerated()), id: \.offset) { n, b in EvidenceRow(evidence: b).controllable("evidence:\(n)", focus: focus).id("evidence:\(n)") }
            if let k = p?.candidates, !k.isEmpty {
                Text("Candidates (best first)").font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ForEach(Array(k.enumerated()), id: \.offset) { n, candidate in
                    let current = Self.current(candidate, i)
                    Button {
                        guard !snapshot.isMatchingBusy, !current else { return }
                        Task {
                            await snapshot.choose(candidate, server, ui: ui)
                            if snapshot.matchingUndo != nil { await setFocus("matching_undo") }
                        }
                    } label: {
                        CandidateRow(candidate: candidate, current: current)
                    }
                    // tvOS: the candidate just chosen (now the current one, with checkmark) stays focusable and has no
                    // effect. Disabled, it would hold on to the focus: the jump to "Undo" was then not accepted.
                    .disabled(!may || Self.locksCurrent && current || isBlocking)
                    .accessibilityLabel(Self.candidateText(candidate, current: current))
                    .accessibilityHint(current ? "" : String(localized: "Uses this candidate as a suggestion."))
                    .controllable("candidate:\(n)", focus: focus)
                    .id("candidate:\(n)")   // Target for "Check identification" at the top (scrollTo needs .id, the identifier is not enough)
                }
                // The poster is the candidate's image (not a real poster): this shows where it comes from
                if title.images?.posterOrigin == "candidate", let n = title.images?.posterAttribution {
                    ImageCreditsRow(attribution: n, identifier: "image_credits_matching")
                }
            } else if pl.loaded(title.id), i.status != .confirmed {
                Text("No candidates. Use “Change…” to enter a different search term, the year, or series and episode.")
                    .font(.caption).foregroundStyle(.secondaryText).identifier("candidates_none")
            } else if !pl.loaded(title.id) {
                HStack { ProgressView(); Text("Loading candidates …").font(.caption).foregroundStyle(.secondaryText) }
            }
            ForEach(pl.duplicates(title.id), id: \.key) { g in
                SameMoviesRow(group: g, own: title.id).controllable("same:\(g.key)", focus: focus)
                if may {
                    Button("Merge") {
                        guard !snapshot.isMatchingBusy else { return }
                        Task { await ui.sameDecide(g, .consolidate, server: server, snapshot: snapshot) }
                    }
                    .disabled(isBlocking)
                    .controllable("same_merge:\(g.key)", focus: focus)
                    Button("Keep Separate") {
                        guard !snapshot.isMatchingBusy else { return }
                        Task { await ui.sameDecide(g, .separated, server: server, snapshot: snapshot) }
                    }
                    .disabled(isBlocking)
                    .controllable("same_separate:\(g.key)", focus: focus)
                }
            }
            if i.status != .confirmed, !waiting {
                Button("Confirm Identification") {
                    guard !snapshot.isMatchingBusy else { return }
                    Task {
                        await snapshot.confirm(server, ui: ui)
                        if snapshot.matchingUndo != nil { await setFocus("matching_undo") }
                    }
                }
                .disabled(!may || isBlocking)
                .controllable("matching_confirm", focus: focus)
                .id("matching_confirm")
            }
            if may {
                Button("Change…") { snapshot.openEditor() }
                    .disabled(snapshot.isMatchingBusy)
                    .accessibilityHint(String(localized: "Enter a search term, year, or series and episode."))
                    .controllable("matching_change", focus: focus)
                    .id("matching_change")
                if let r = snapshot.matchingUndo {
                    Button("Undo") {
                        guard !snapshot.isMatchingBusy else { return }
                        Task {
                            await snapshot.undo(server, ui: ui)
                            if snapshot.matchingUndo == nil { await setFocus("matching_change") }
                        }
                    }
                    .disabled(isBlocking)
                    .accessibilityHint(String(localized: "Reverts: \(r.text)"))
                    .controllable("matching_undo", focus: focus)
                    .id("matching_undo")
                }
            }
            if snapshot.isMatchingBusy {
                HStack { ProgressView(); Text("Sending to the server …").font(.caption).foregroundStyle(.secondaryText) }
                    .accessibilityElement(children: .combine).identifier("matching_working")
            }
            if waiting {
                Text("Checking permissions …").font(.caption).foregroundStyle(.secondaryText).identifier("rights_check")
            } else if !may {
                Text("Changes need the permission pflegen (maintain).").font(.caption).foregroundStyle(.secondaryText)
            }
            if let m = snapshot.matchingNotice { Text(m).font(.caption).foregroundStyle(Color.warningText) }
            if snapshot.matchingAwaitsSync {
                Text("The server looks for candidates for the new search term during its next lookup.")
                    .font(.caption).foregroundStyle(.secondaryText).identifier("matching_reconcile")
            }
            if let lp = title.lastCheck {
                LabeledContent("Last check", value: "\(lp.result.rawValue) · \(lp.model) · \(Self.date(lp.checkedAt))")
            }
        } header: {
            Text("Identification").id(MatchingSection.anchor)
        }
        .task(id: title.id) {
            // Ask fresh after a changed search term (new candidates do not always announce themselves with an event)
            if snapshot.matchingAwaitsSync { pl.forget(title.id) }
            await pl.loadIfNeeded(server, title: title.id)
        }
    }

    /// Target for "Check identification" at the top of the page (ScrollViewReader)
    static let anchor = "matching_section"

    static func current(_ k: CheckItem.Candidate, _ i: Identity) -> Bool {
        k.tmdbId != nil && k.tmdbId == i.tmdbId || k.wikidataId != nil && k.wikidataId == i.wikidataId
    }

    /// For VoiceOver: title, year, original title, match, source, reasons, current
    static func candidateText(_ k: CheckItem.Candidate, current: Bool) -> String {
        var t = k.title
        if let j = k.year { t += ", " + String(j) }
        if let o = originalTitle(k) { t += ", " + String(localized: "original title \(o)") }
        if let p = k.points { t += ", " + String(localized: "\(p.formatted(.percent.precision(.fractionLength(0)))) match") }
        if let q = k.source { t += ", " + String(localized: "via \(origin(q))", comment: "Source of a candidate, e.g.: via TMDB") }
        let g = reasons(k)
        if !g.isEmpty { t += ", " + g.joined(separator: ", ") }
        if current { t += ", " + String(localized: "current identification") }
        return t
    }

    /// Original title if it differs from the title (otherwise the same name would appear twice)
    static func originalTitle(_ k: CheckItem.Candidate) -> String? {
        guard let o = k.originalTitle?.trimmingCharacters(in: .whitespaces), !o.isEmpty,
              o.compare(k.title, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame else { return nil }
        return o
    }

    /// Reasons for the score in the app's language (messages `kandidat_*`), in the server's order
    static func reasons(_ k: CheckItem.Candidate) -> [String] {
        (k.reasons ?? []).map { ServerMessage.text($0.textCode, $0.textValues, otherwise: $0.text) }
    }

    /// Codes that speak against a candidate: they explain a doubt better than a matching title
    static let counterReasons: Set<String> = ["candidate_year_different", "candidate_year_near", "candidate_runtime_different",
                                            "candidate_is_series", "candidate_is_movie"]

    /// The best reason for the notice at the top: for the best candidate (the server sorts, best first) the first one
    /// that speaks against it (why check), otherwise its first (the server orders by score: title, search text, year …)
    static func bestReason(_ k: CheckItem.Candidate) -> String? {
        guard let g = k.reasons, !g.isEmpty else { return nil }
        let b = g.first { counterReasons.contains($0.textCode ?? "") } ?? g[0]
        return ServerMessage.text(b.textCode, b.textValues, otherwise: b.text)
    }

    /// Doubts about the identification that are worth a notice at the top of the page: open, or a piece of evidence does
    /// not match. A mere suggestion is not (on the Pi almost all titles are suggestions, the notice would be everywhere).
    static func doubts(_ i: Identity) -> String? {
        let n = i.evidence.filter { $0.matches == false }.count
        if n > 0 { return String(localized: "Check identification: \(n) pieces of evidence do not match") }
        if i.status == .open { return String(localized: "Check identification: still open") }
        return nil
    }

    /// Second line of the notice at the top: the best candidate with year and its best reason, once the check list is there
    static func doubtCandidate(_ p: CheckItem?) -> String? {
        guard let k = p?.candidates?.first else { return nil }
        let name = k.title + (k.year.map { " (\($0))" } ?? "")
        guard let g = bestReason(k) else { return String(localized: "Best candidate: \(name)") }
        return String(localized: "Best candidate: \(name) · \(g)")
    }

    static func origin(_ h: CineviaProtocol.Origin) -> String {
        switch h {
        case .filename: String(localized: "File name", comment: "Source of an identification")
        case .existing: String(localized: "Inventory list", comment: "Source of an identification")
        case .disc: String(localized: "Disc information", comment: "Source of an identification")
        case .sidecar: String(localized: "Sidecar file", comment: "Source of an identification")
        case .nfo: String(localized: "NFO file", comment: "Source of an identification")
        case .tmdb: String(localized: "TMDB", comment: "Source of an identification")
        case .wikidata: String(localized: "Wikidata", comment: "Source of an identification")
        case .user: String(localized: "by hand", comment: "Source of an identification")
        default: h.rawValue
        }
    }

    /// Focus after an own change on `id` ("Undo" or "Change…"). On tvOS the target row is often below the bottom
    /// edge of the screen; a list row outside the screen is not created, and a focus on it is discarded (measured:
    /// frame 0…0, focus stayed on the candidate). So scroll there first, then set it, and repeat both until the focus
    /// is there: the first time the list may not know the new row yet (it is created in the same step as the new
    /// state), and a scrolling list discards the focus as well. As soon as it is accepted the loop stops; so it does
    /// not pull it back when the user has already moved on.
    func setFocus(_ id: String) async {
        #if os(tvOS)
        // tvOS only: on iOS and the Mac no focus leads, scrolling after a tap would shift the page
        for (n, ms) in [30, 150, 300, 600, 1000, 1500].enumerated() {
            try? await Task.sleep(for: .milliseconds(ms))
            if focus.wrappedValue == id { return }
            scroll?.scrollTo(id, anchor: .center)
            try? await Task.sleep(for: .milliseconds(80))
            focus.wrappedValue = id
            try? await Task.sleep(for: .milliseconds(80))
            if focus.wrappedValue == id {
                if n > 0 { LaunchArguments.log("MATCHING focus on \(id) on attempt \(n + 1)") }
                return
            }
        }
        LaunchArguments.log("MATCHING focus on \(id) not accepted, is on \(focus.wrappedValue ?? "-")")
        #else
        await Self.focus(id, focus)
        #endif
    }

    /// Focus after an action: the target row only appears with the new state, and the chosen candidate gets disabled
    /// (tvOS then moves the focus somewhere). So set it several times until it is there. Not longer: a loop that keeps
    /// setting it pulls the focus back when the user has already moved on (suite: "up" from "Change…" did not
    /// arrive).
    @MainActor
    static func focus(_ id: String, _ focus: FocusState<String?>.Binding) async {
        for ms in [0, 120, 300, 600, 1000] {
            if ms > 0 { try? await Task.sleep(for: .milliseconds(ms)) }
            if focus.wrappedValue == id { return }
            focus.wrappedValue = id
        }
        if focus.wrappedValue != id { LaunchArguments.log("MATCHING focus on \(id) not accepted, is on \(focus.wrappedValue ?? "-")") }
    }

    static func status(_ i: Identity) -> String {
        var t = name(i.status)
        if i.locked { t += ", " + (i.lockedBy.map { String(localized: "locked by \($0)") } ?? String(localized: "locked")) }
        let ids = [i.tmdbId.map { "TMDB \($0)" }, i.wikidataId.map { "Wikidata \($0)" }].compactMap { $0 }
        if !ids.isEmpty { t += " · " + ids.joined(separator: ", ") }
        return t
    }

    static func name(_ s: MatchStatus) -> String {
        switch s {
        case .confirmed: String(localized: "confirmed", comment: "Identification of a title")
        case .suggestion: String(localized: "suggested", comment: "Identification of a title")
        case .open: String(localized: "open", comment: "Identification of a title")
        default: s.rawValue
        }
    }

    static func date(_ z: Timestamp) -> String {
        guard let d = ServerConnection.timestamp(z) else { return z }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

/// One row of the candidate list: image (via the server, placeholder without), title with year, original title, source
/// and match, the reasons for the score. VoiceOver reads the candidate text of the matching section (on the button).
struct CandidateRow: View {
    let candidate: CheckItem.Candidate
    let current: Bool

    var body: some View {
        let k = candidate
        HStack(alignment: .top, spacing: 12) {
            CandidateImage(image: k.image)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(k.title)\(k.year.map { " (\($0))" } ?? "")").font(.body.weight(.semibold))
                if let o = MatchingSection.originalTitle(k) {
                    Text("Original title: \(o)").font(.caption)
                }
                let info = [k.source.map { MatchingSection.origin($0) },
                            k.points.map { String(localized: "\($0.formatted(.percent.precision(.fractionLength(0)))) match") }]
                    .compactMap { $0 }
                if !info.isEmpty { Text(verbatim: info.joined(separator: " · ")).font(.caption).foregroundStyle(.secondaryText) }
                let g = MatchingSection.reasons(k)
                if !g.isEmpty {
                    Text(verbatim: g.joined(separator: " · ")).font(.caption).foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if current { Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true) }
        }
    }
}

/// Image of a candidate in a 2:3 aspect ratio via the server (`candidates[].image`), cached like the posters
/// (`AppUI` candidate images); a placeholder without an image or while it loads. Decorative for VoiceOver (the
/// button reads title, year and reasons).
struct CandidateImage: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    let image: String?

    #if os(tvOS)
    static let width: CGFloat = 80
    #elseif os(macOS)
    static let width: CGFloat = 44
    #else
    static let width: CGFloat = 48
    #endif

    var body: some View {
        let cache = ui.candidateImages
        let snapshot: PosterCache.Status? = image.map { cache.snapshot($0) } ?? .isNone
        Color.clear
            .frame(width: Self.width, height: Self.width * 3 / 2)
            .overlay {
                if case .image(let b)? = snapshot {
                    Image(decorative: b, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                        Image(systemName: "film").font(.system(size: Self.width * 0.35)).foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
            .onAppear {
                guard let image else { return }
                cache.appeared(image)
                cache.request(image, server)
            }
            .onDisappear { if let image { cache.vanished(image) } }
    }
}

/// "Change Identification" form: search term and year, movie or episode of a series (series, season, episode). The
/// input lives in `TitleState` (control fills the same one, `change_matching`). IDs `matching_field_title`,
/// `matching_field_year`, `matching_field_kind`, `matching_field_series`, `matching_field_season`, `matching_field_episode`,
/// `matching_error`, `matching_send`, `matching_cancel`.
struct ChangeMatchingView: View {
    @Environment(ServerConnection.self) private var server
    @Environment(AppUI.self) private var ui
    @Bindable var snapshot: TitleState

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $snapshot.matchingInput.title)
                        .identifier("matching_field_title")
                    TextField("Year (leave empty if unknown)", text: $snapshot.matchingInput.year)
                        .digitPad()
                        .identifier("matching_field_year")
                } header: {
                    Text("Search term")
                } footer: {
                    Text("The server searches for candidates using title and year. The previous ID (TMDB, Wikidata) is removed.")
                }
                Section {
                    Picker("Type", selection: $snapshot.matchingInput.episode) {
                        Text("Movie").tag(false)
                        Text("Episode of a series").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .identifier("matching_field_kind")
                    if snapshot.matchingInput.episode {
                        TextField("Series", text: $snapshot.matchingInput.series).identifier("matching_field_series")
                        TextField("Season", text: $snapshot.matchingInput.season).digitPad().identifier("matching_field_season")
                        TextField("Episode", text: $snapshot.matchingInput.number).digitPad().identifier("matching_field_episode")
                    }
                }
                if let f = snapshot.matchingInputError {
                    Text(f).foregroundStyle(Color.failure).identifier("matching_error")
                }
                Section {
                    Button("Apply") { Task { await snapshot.applyChange(server, ui: ui) } }
                        #if !os(tvOS)
                        .keyboardShortcut(.defaultAction)
                        #endif
                        .disabled(snapshot.isMatchingBusy)
                        .identifier("matching_send")
                    if snapshot.isMatchingBusy {
                        HStack { ProgressView(); Text("Sending to the server …").foregroundStyle(.secondaryText) }
                    }
                    #if os(tvOS)
                    Button("Cancel", role: .cancel) { snapshot.isChangeMatchingOpen = false }
                        .identifier("matching_cancel")
                    #endif
                }
            }
            .navigationTitle("Change Identification")
            #if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { snapshot.isChangeMatchingOpen = false }.identifier("matching_cancel")
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }
}

private extension View {
    /// Number pad for year, season, episode (iOS, tvOS)
    @ViewBuilder func digitPad() -> some View {
        #if os(iOS) || os(tvOS)
        self.keyboardType(.numberPad)
        #else
        self
        #endif
    }
}

/// A pair (or more) of possibly identical movies: the titles with year and version count, the server's reason
private struct SameMoviesRow: View {
    let group: Duplicates
    let own: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Same movie?").font(.callout.weight(.semibold))
            ForEach(Array(group.title.enumerated()), id: \.element.id) { n, t in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: t.id == own ? "film.fill" : "film").foregroundStyle(.secondaryText)
                    Text(verbatim: "\(t.title)\(t.year.map { " (\($0))" } ?? "")")
                    Spacer()
                    Text(n == 0 ? String(localized: "\(t.id) · stays") : t.id).font(.caption).foregroundStyle(.secondaryText)
                }
            }
            Text(group.reasonDisplay).font(.caption).foregroundStyle(.secondaryText)
        }
        #if os(tvOS)
        .focusable()
        #endif
        .accessibilityElement(children: .combine)
    }
}

struct EvidenceRow: View {
    let evidence: Evidence

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: evidence.matches == true ? "checkmark.circle" : evidence.matches == false ? "xmark.circle" : "circle.dashed")
                .foregroundStyle(evidence.matches == true ? .green : evidence.matches == false ? Color.warningText : Color.secondaryText)
                .accessibilityLabel(evidence.matches == true ? String(localized: "matches") : evidence.matches == false ? String(localized: "does not match")
                                    : String(localized: "no comparison"))
            VStack(alignment: .leading, spacing: 2) {
                // If the value is a text from the server (note), it carries a message code
                Text("\(evidence.field.rawValue): \(ServerMessage.text(evidence.valueCode, evidence.valueValues, otherwise: Self.value(evidence.value, evidence.field)))").font(.callout)
                Text(evidence.source.rawValue + (evidence.comparisonSource.map { " " + String(localized: "against \($0.rawValue): \(evidence.comparisonValue.map { Self.value($0, evidence.field) } ?? "-")") } ?? ""))
                    .font(.caption).foregroundStyle(.secondaryText)
                // Compared but without a verdict (server session 59): e.g. "different version possible" for the runtime
                if let hint = evidence.hintDisplay {
                    Text(hint).font(.caption).foregroundStyle(.secondaryText)
                }
            }
        }
        #if os(tvOS)
        .focusable()
        #endif
        // one element (otherwise the symbol image carries the identifier "checkmark.circle" and all evidence rows look the same)
        .accessibilityElement(children: .combine)
    }

    /// Runtime in minutes instead of seconds (the server gives seconds; next to `runtime_parts` "45 min against 90 min",
    /// so that the sum of the parts in the hint is readable), other fields as delivered
    static func value(_ w: JSONValue, _ field: EvidenceField) -> String {
        guard field == .runtime else { return Self.text(w) }
        let s: Double? = switch w {
        case .whole(let n): Double(n)
        case .number(let z): z
        case .text(let t): Double(t)
        default: nil
        }
        guard let s, s >= 0 else { return Self.text(w) }
        return String(localized: "\(Int((s / 60).rounded())) min")
    }

    static func text(_ w: JSONValue) -> String {
        switch w {
        case .text(let s): s
        case .whole(let n): String(n)
        case .number(let z): z == z.rounded() ? String(Int(z)) : z.formatted(.number.precision(.fractionLength(1)))
        case .bool(let b): b ? String(localized: "yes") : String(localized: "no")
        case .null: "-"
        default: "\(w)"
        }
    }
}

/// Expandable chapters of a version; a chapter plays from its start. IDs `kapitelliste:<file>`,
/// `kapitelstart:<file>:<n>`.
struct ChapterSection: View {
    let file: String
    let chapters: [CineviaProtocol.ChapterInfo]
    let canPlay: Bool
    /// Expanded (the "Chapters" button in the header of the detail page expands it from outside)
    @Binding var open: Bool
    let focus: FocusState<String?>.Binding
    let onPlay: (Double) -> Void

    var body: some View {
        Button {
            open.toggle()
        } label: {
            // HStack instead of Label: the audit reports a Label in list rows as truncated
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: open ? "chevron.down" : "chevron.right").accessibilityHidden(true)
                Text("Chapters (\(chapters.count))")
            }
        }
        .controllable("chapter_list:\(file)", focus: focus)
        if open {
            ForEach(chapters, id: \.number) { k in
                Button {
                    onPlay(k.start)
                } label: {
                    HStack {
                        Text(k.number, format: .number).monospacedDigit().foregroundStyle(.secondaryText).frame(minWidth: 28, alignment: .trailing)
                        Text(k.title ?? String(localized: "Chapter \(k.number)"))
                        Spacer()
                        Text(TimeFormat.text(k.start)).monospacedDigit().foregroundStyle(.secondaryText)
                    }
                }
                .disabled(!canPlay)
                .controllable("chapter_start:\(file):\(k.number)", focus: focus)
            }
        }
    }
}
