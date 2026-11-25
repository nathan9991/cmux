@testable import CmuxNextPalette
import Testing

/// The palette's navigation reducer and scope graph moved from Swift to Rust (cmux-palette-ranker
/// src/nav). These pin the Swift reducer's behaviour through the bridge the model uses: the same
/// effects, states and graph problems the deleted `PaletteNavReducer.reduce` and
/// `PaletteScopeGraph.register` gave (plans/cmux-next/palette-scopes.md section 4.3).
@MainActor
@Suite
struct PaletteNavCoreParityTests {
    private static func descriptor(_ id: PaletteScopeID, prefix: String? = nil, keywords: [String] = [],
                                   parents: PaletteScopeDescriptor.Parents = .root,
                                   emptyQuerySelection: Int = 0) -> PaletteScopeDescriptor {
        PaletteScopeDescriptor(id: id, title: id.rawValue, symbol: "circle", placeholder: "", prefix: prefix,
                               keywords: keywords, parents: parents, emptyQuerySelection: emptyQuerySelection)
    }

    private static let root = PaletteScopeDescriptor(id: .root, title: "Commands", symbol: "command", placeholder: "")

    private static func core() -> PaletteNavCore {
        let core = PaletteNavCore()
        core.install(PaletteNavReducer(graph: PaletteScopeGraph(root: root, scopes: [
            descriptor("tabs", prefix: "@", keywords: ["tabs"], emptyQuerySelection: 1),
            descriptor("workspaces", prefix: "#", keywords: ["ws"]),
            descriptor("actions", parents: .anywhere),
        ])))
        return core
    }

    private static func batch(_ state: PaletteNavState, _ ids: [String], isFinal: Bool = true) -> PaletteNavEvent {
        let top = state.top!
        return .results(levelID: top.id, generation: top.generation, rows: ids.map { PaletteNavRow(id: $0) },
                        replace: true, isFinal: isFinal)
    }

    @Test func openOnAScopeStacksItAboveTheRoot() {
        let core = Self.core()
        var state = PaletteNavState()
        let effects = core.reduce(.open(scope: "tabs", query: "abc"), into: &state)
        #expect(effects == [
            .load(levelID: 1, scope: .root, query: "", generation: 1, context: nil),
            .load(levelID: 2, scope: "tabs", query: "abc", generation: 1, context: nil),
            .announceEntered("tabs"),
        ])
        #expect(state.isOpen && state.depth == 2 && state.nextLevelID == 3)
        #expect(state.levels[0].entry == .root && state.levels[1].entry == .opened)
        #expect(state.levels[1].query == "abc" && state.levels[1].isLoading && state.levels[1].pendingReset)
    }

    @Test func aPrefixEntersAndBackspacePops() {
        let core = Self.core()
        var state = PaletteNavState()
        _ = core.reduce(.open(scope: nil, query: ""), into: &state)
        _ = core.reduce(.setQuery("@foo"), into: &state)
        #expect(state.scopePath == [.root, "tabs"])
        #expect(state.levels[1].entry == .prefix("@") && state.levels[1].query == "foo")
        _ = core.reduce(.setQuery(""), into: &state)
        let effects = core.reduce(.backspaceOnEmpty, into: &state)
        #expect(effects == [
            .cancel(levelID: 2),
            .load(levelID: 1, scope: .root, query: "", generation: 2, context: nil),
            .announceLeft(to: .root),
        ])
        #expect(core.reduce(.backspaceOnEmpty, into: &state).isEmpty)
        #expect(state.isOpen)
    }

    @Test func aKeywordAndTabEntersAndClearsTheParent() {
        let core = Self.core()
        var state = PaletteNavState()
        _ = core.reduce(.open(scope: nil, query: ""), into: &state)
        _ = core.reduce(.setQuery(" WS "), into: &state)
        _ = core.reduce(.tab, into: &state)
        #expect(state.scopePath == [.root, "workspaces"])
        #expect(state.levels[1].entry == .keyword("ws") && state.levels[0].query.isEmpty)
    }

    @Test func rowsCrossOnlyWhenTheyChangeAndSelectionFollows() {
        let core = Self.core()
        var state = PaletteNavState()
        _ = core.reduce(.open(scope: "tabs", query: ""), into: &state)
        _ = core.reduce(Self.batch(state, ["current", "previous", "older"]), into: &state)
        // An empty query selects the scope's row (Search Tabs: the previous tab).
        #expect(state.levels[1].selection == "previous")
        _ = core.reduce(.move(1), into: &state)
        #expect(state.levels[1].rows.map(\.id) == ["current", "previous", "older"])
        #expect(state.levels[1].selection == "older" && state.levels[1].selectionPinned)
        _ = core.reduce(.move(1), into: &state)
        #expect(state.levels[1].selection == "current")
    }

    @Test func returnWaitsForFreshRowsThenRunsTheDefaultRow() {
        let core = Self.core()
        var state = PaletteNavState()
        _ = core.reduce(.open(scope: nil, query: ""), into: &state)
        _ = core.reduce(Self.batch(state, ["a", "b"]), into: &state)
        _ = core.reduce(.setQuery("q"), into: &state)
        #expect(core.reduce(.activate(nil), into: &state).isEmpty)
        #expect(state.levels[0].pendingSubmit)
        #expect(core.reduce(Self.batch(state, ["c", "d"]), into: &state) == [.run(levelID: 1, rowID: "c")])
    }

    @Test func escapeClearsThenClosesAndDepthIsLimited() {
        let core = Self.core()
        core.install(PaletteNavReducer(graph: PaletteScopeGraph(root: Self.root, scopes: [Self.descriptor("tabs")]),
                                       config: PaletteNavConfig(maxDepth: 2)))
        var state = PaletteNavState()
        _ = core.reduce(.open(scope: "tabs", query: "x"), into: &state)
        #expect(core.reduce(.push("tabs", row: nil, query: ""), into: &state) == [.refused(.depthLimit)])
        _ = core.reduce(.escape, into: &state)
        #expect(state.levels[1].query.isEmpty)
        #expect(core.reduce(.escape, into: &state) == [.cancel(levelID: 2), .cancel(levelID: 1), .dismiss])
        #expect(!state.isOpen && state.levels.isEmpty)
    }

    @Test func theGraphRefusesCollisionsAndTheUsersPrefixWins() {
        let graph = PaletteScopeGraph(root: Self.root, scopes: [
            Self.descriptor("a", prefix: "@", keywords: ["Alpha"]),
            Self.descriptor(.root),
            Self.descriptor("a"),
            Self.descriptor("b", prefix: "@", keywords: ["alpha", "beta"]),
            Self.descriptor("c", prefix: "x"),
            Self.descriptor("d", prefix: "!"),
        ], assigned: ["d": "%", "e": "toolong"])
        #expect(graph.order == ["a", "b", "c", "d"])
        #expect(graph.scopes["a"]?.keywords == ["alpha"] && graph.scopes["b"]?.keywords == ["beta"])
        #expect(graph.scopes["b"]?.prefix == nil && graph.scopes["c"]?.prefix == nil && graph.scopes["d"]?.prefix == "%")
        #expect(graph.problems == [
            .reservedID(.root), .duplicateID("a"), .prefixCollision("b", with: "a", prefix: "@"),
            .keywordCollision("b", with: "a", keyword: "alpha"), .invalidPrefix("c", "x"),
        ])
        #expect(graph.root.parents == .only([]))
        #expect(graph.child(of: .root, keyword: " ALPHA ")?.id == "a")
    }
}
