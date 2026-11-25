import CCmuxPaletteRankerFFI
public import Foundation
import os

/// Thin native caller of the palette's Rust navigation core (cmux-palette-ranker src/nav, the
/// `cmux_palette_nav_*` C ABI linked through CCmuxAppFFI): the scope graph's registration and the
/// navigation reducer. One handle holds the graph, the entry config and the navigation state; each
/// step sends one event and copies back the effects and the state (a level's rows only when they
/// changed). The palette performs the effects and draws.
public final class PaletteNavCore {
    private nonisolated static let logger = Logger(subsystem: "com.cmuxterm.app.next", category: "palette.nav")
    // crash-allow: the handle is used only by its owner (the palette model, main actor).
    nonisolated(unsafe) private let handle: OpaquePointer?

    public init() {
        handle = cmux_palette_nav_new()
    }

    deinit {
        cmux_palette_nav_free(handle)
    }

    /// Installs `rules` (the graph and the entry config) for the next steps; the state stays.
    public func install(_ rules: PaletteNavReducer) {
        var graph = Self.graphRequest(root: rules.graph.root, scopes: rules.graph.order.compactMap { rules.graph.scopes[$0] },
                                      assigned: [:])
        graph["install"] = true
        _ = Self.call(handle, graph)
        _ = Self.call(handle, ["op": "config", "config": [
            "prefixEntry": rules.config.prefixEntry,
            "keywordEntry": rules.config.keywordEntry,
            "maxDepth": rules.config.maxDepth,
        ]])
    }

    /// Applies `event` to the state the core holds, copies that state into `state` and returns the
    /// effects to perform, in order.
    public func reduce(_ event: PaletteNavEvent, into state: inout PaletteNavState) -> [PaletteNavEffect] {
        guard let answer = Self.call(handle, ["op": "reduce", "events": [Self.encode(event)]]) as? [String: Any],
              let snapshot = answer["state"] as? [String: Any] else { return [] }
        state = Self.decodeState(snapshot, previous: state)
        return (answer["effects"] as? [[String: Any]] ?? []).compactMap(Self.decodeEffect)
    }

    // MARK: Graph

    /// Registers `scopes` under `root` in Rust (collisions, invalid prefixes, `assigned`) and returns
    /// the registered graph: the root, the scopes in order and the problems.
    nonisolated static func registerGraph(
        root: PaletteScopeDescriptor, scopes: [PaletteScopeDescriptor], assigned: [PaletteScopeID: String?]
    ) -> (root: PaletteScopeDescriptor, scopes: [PaletteScopeDescriptor], problems: [PaletteScopeGraph.Problem]) {
        let fallbackRoot = PaletteScopeDescriptor(
            id: .root, title: root.title, symbol: root.symbol, placeholder: root.placeholder, parents: .only([]),
            emptyQuerySelection: root.emptyQuerySelection, openAction: root.openAction, owner: root.owner)
        let handle = cmux_palette_nav_new()
        defer { cmux_palette_nav_free(handle) }
        guard let answer = call(handle, graphRequest(root: root, scopes: scopes, assigned: assigned)) as? [String: Any],
              let registeredRoot = (answer["root"] as? [String: Any]).flatMap(decodeDescriptor) else {
            return (fallbackRoot, [], [])
        }
        let registered = (answer["scopes"] as? [[String: Any]] ?? []).compactMap(decodeDescriptor)
        let problems = (answer["problems"] as? [[String: Any]] ?? []).compactMap(decodeProblem)
        return (registeredRoot, registered, problems)
    }

    nonisolated private static func graphRequest(
        root: PaletteScopeDescriptor, scopes: [PaletteScopeDescriptor], assigned: [PaletteScopeID: String?]
    ) -> [String: Any] {
        var choices: [String: Any] = [:]
        for (id, prefix) in assigned { choices[id.rawValue] = prefix.map { $0 as Any } ?? NSNull() }
        return ["op": "graph", "root": encode(root), "scopes": scopes.map(encode), "assigned": choices]
    }

    nonisolated private static func encode(_ descriptor: PaletteScopeDescriptor) -> [String: Any] {
        let parents: [String: Any] = switch descriptor.parents {
        case .root: ["kind": "root"]
        case .anywhere: ["kind": "anywhere"]
        case .only(let set): ["kind": "only", "scopes": set.map(\.rawValue).sorted()]
        }
        return [
            "id": descriptor.id.rawValue,
            "title": descriptor.title,
            "symbol": descriptor.symbol,
            "placeholder": descriptor.placeholder,
            "prefix": descriptor.prefix.map { $0 as Any } ?? NSNull(),
            "keywords": descriptor.keywords,
            "parents": parents,
            "emptyQuerySelection": descriptor.emptyQuerySelection,
            "openAction": descriptor.openAction.map { $0 as Any } ?? NSNull(),
            "owner": descriptor.owner,
        ]
    }

    nonisolated private static func decodeDescriptor(_ json: [String: Any]) -> PaletteScopeDescriptor? {
        guard let id = json["id"] as? String else { return nil }
        let parentsJSON = json["parents"] as? [String: Any]
        let parents: PaletteScopeDescriptor.Parents = switch parentsJSON?["kind"] as? String {
        case "anywhere": .anywhere
        case "only": .only(Set((parentsJSON?["scopes"] as? [String] ?? []).map(PaletteScopeID.init(rawValue:))))
        default: .root
        }
        return PaletteScopeDescriptor(
            id: PaletteScopeID(rawValue: id), title: json["title"] as? String ?? "", symbol: json["symbol"] as? String ?? "",
            placeholder: json["placeholder"] as? String ?? "", prefix: json["prefix"] as? String,
            keywords: json["keywords"] as? [String] ?? [], parents: parents,
            emptyQuerySelection: json["emptyQuerySelection"] as? Int ?? 0, openAction: json["openAction"] as? String,
            owner: json["owner"] as? String ?? "client")
    }

    nonisolated private static func decodeProblem(_ json: [String: Any]) -> PaletteScopeGraph.Problem? {
        let id = PaletteScopeID(rawValue: json["id"] as? String ?? "")
        let with = PaletteScopeID(rawValue: json["with"] as? String ?? "")
        switch json["kind"] as? String {
        case "reservedId": return .reservedID(id)
        case "duplicateId": return .duplicateID(id)
        case "invalidPrefix": return .invalidPrefix(id, json["prefix"] as? String ?? "")
        case "prefixCollision": return .prefixCollision(id, with: with, prefix: json["prefix"] as? String ?? "")
        case "keywordCollision": return .keywordCollision(id, with: with, keyword: json["keyword"] as? String ?? "")
        default: return nil
        }
    }

    // MARK: Events, effects and state

    nonisolated static func encode(_ event: PaletteNavEvent) -> [String: Any] {
        func optional(_ value: String?) -> Any { value.map { $0 as Any } ?? NSNull() }
        switch event {
        case .open(let scope, let query): return ["type": "open", "scope": optional(scope?.rawValue), "query": query]
        case .close: return ["type": "close"]
        case .setQuery(let text, let allowsScopeEntry):
            return ["type": "setQuery", "text": text, "allowsScopeEntry": allowsScopeEntry]
        case .backspaceOnEmpty: return ["type": "backspaceOnEmpty"]
        case .tab: return ["type": "tab"]
        case .shiftTab: return ["type": "shiftTab"]
        case .escape: return ["type": "escape"]
        case .popTo(let index): return ["type": "popTo", "index": index]
        case .activate(let rowID): return ["type": "activate", "rowID": optional(rowID)]
        case .push(let scope, let row, let query):
            return ["type": "push", "scope": scope.rawValue, "row": optional(row), "query": query]
        case .move(let delta): return ["type": "move", "delta": delta]
        case .select(let rowID): return ["type": "select", "rowID": rowID]
        case .clearSelection: return ["type": "clearSelection"]
        case .results(let levelID, let generation, let rows, let replace, let isFinal, let emptyQuerySelection, let provisional):
            return [
                "type": "results", "levelID": levelID, "generation": generation,
                "rows": rows.map { row -> [String: Any] in
                    var json: [String: Any] = ["id": row.id, "isEnabled": row.isEnabled]
                    if let enters = row.enters { json["enters"] = enters.rawValue }
                    if let drills = row.drills { json["drills"] = drills.rawValue }
                    return json
                },
                "replace": replace, "isFinal": isFinal,
                "emptyQuerySelection": emptyQuerySelection.map { $0 as Any } ?? NSNull(), "provisional": provisional,
            ]
        case .refresh: return ["type": "refresh"]
        case .restart(let query): return ["type": "restart", "query": query]
        }
    }

    nonisolated static func decodeEffect(_ json: [String: Any]) -> PaletteNavEffect? {
        let levelID = json["levelID"] as? Int ?? 0
        switch json["type"] as? String {
        case "load":
            return .load(levelID: levelID, scope: PaletteScopeID(rawValue: json["scope"] as? String ?? ""),
                         query: json["query"] as? String ?? "", generation: json["generation"] as? Int ?? 0,
                         context: json["context"] as? String)
        case "cancel": return .cancel(levelID: levelID)
        case "run": return .run(levelID: levelID, rowID: json["rowID"] as? String ?? "")
        case "openActions": return .openActions(rowID: json["rowID"] as? String ?? "")
        case "dismiss": return .dismiss
        case "announceEntered": return .announceEntered(PaletteScopeID(rawValue: json["scope"] as? String ?? ""))
        case "announceLeft": return .announceLeft(to: PaletteScopeID(rawValue: json["to"] as? String ?? ""))
        case "refused": return .refused(.depthLimit)
        default: return nil
        }
    }

    /// The state of `snapshot`; a level without `rows` keeps the rows it has in `previous`.
    nonisolated static func decodeState(_ snapshot: [String: Any], previous: PaletteNavState) -> PaletteNavState {
        var state = PaletteNavState()
        state.isOpen = snapshot["isOpen"] as? Bool ?? false
        state.nextLevelID = snapshot["nextLevelID"] as? Int ?? previous.nextLevelID
        state.levels = (snapshot["levels"] as? [[String: Any]] ?? []).compactMap { json in
            guard let id = json["id"] as? Int, let scope = json["scope"] as? String else { return nil }
            var level = PaletteNavLevel(id: id, scope: PaletteScopeID(rawValue: scope), entry: decodeEntry(json["entry"]),
                                        query: json["query"] as? String ?? "")
            level.generation = json["generation"] as? Int ?? 1
            if let rows = json["rows"] as? [[String: Any]] {
                level.rows = rows.compactMap { row in
                    guard let id = row["id"] as? String else { return nil }
                    return PaletteNavRow(id: id, enters: (row["enters"] as? String).map(PaletteScopeID.init(rawValue:)),
                                         drills: (row["drills"] as? String).map(PaletteScopeID.init(rawValue:)),
                                         isEnabled: row["isEnabled"] as? Bool ?? true)
                }
            } else {
                level.rows = previous.levels.first { $0.id == id }?.rows ?? []
            }
            level.rowsGeneration = json["rowsGeneration"] as? Int ?? 0
            level.rowsQuery = json["rowsQuery"] as? String
            level.isLoading = json["isLoading"] as? Bool ?? false
            level.selection = json["selection"] as? String
            level.selectionSuppressed = json["selectionSuppressed"] as? Bool ?? false
            level.pendingReset = json["pendingReset"] as? Bool ?? false
            level.pendingSubmit = json["pendingSubmit"] as? Bool ?? false
            level.selectionPinned = json["selectionPinned"] as? Bool ?? false
            level.pendingChoice = json["pendingChoice"] as? String
            level.emptyQuerySelection = json["emptyQuerySelection"] as? Int
            return level
        }
        return state
    }

    nonisolated private static func decodeEntry(_ value: Any?) -> PaletteNavLevel.Entry {
        let json = value as? [String: Any]
        let text = json?["value"] as? String
        switch json?["kind"] as? String {
        case "opened": return .opened
        case "prefix": return .prefix(text ?? "")
        case "keyword": return .keyword(text ?? "")
        case "row": return .row(text ?? "")
        case "drill": return .drill(text ?? "")
        case "command": return .command(text)
        default: return .root
        }
    }

    // MARK: Calls

    /// Answers one stateless request (`tabSearchRows`) on a handle of its own.
    nonisolated static func answer(_ request: [String: Any]) -> Any? {
        let handle = cmux_palette_nav_new()
        defer { cmux_palette_nav_free(handle) }
        return call(handle, request)
    }

    /// Sends one JSON request and parses the answer; nil (and a log line) when the core refuses it.
    nonisolated private static func call(_ handle: OpaquePointer?, _ request: [String: Any]) -> Any? {
        guard let handle, let data = try? JSONSerialization.data(withJSONObject: request) else { return nil }
        var response: UnsafePointer<UInt8>?
        var responseLength = 0
        let code = data.withUnsafeBytes { bytes in
            cmux_palette_nav_call(handle, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &response, &responseLength)
        }
        guard let response else { return nil }
        // The bytes stay valid until the next call on this handle: parse them now.
        let body = Data(bytes: response, count: responseLength)
        guard code == CMUX_PALETTE_RANKER_OK else {
            logger.error("palette nav refused a request: \(String(decoding: body, as: UTF8.self), privacy: .public)")
            return nil
        }
        return try? JSONSerialization.jsonObject(with: body)
    }
}
