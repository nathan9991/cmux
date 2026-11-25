/// Which entry gestures are on (Debug Settings `palette.scopeEntry`) and
/// how deep scopes nest.
nonisolated public struct PaletteNavConfig: Equatable, Sendable {
    /// A prefix typed into an empty query enters its scope.
    public var prefixEntry: Bool
    /// A keyword plus Tab enters its scope.
    public var keywordEntry: Bool
    public var maxDepth: Int

    public init(prefixEntry: Bool = true, keywordEntry: Bool = true, maxDepth: Int = 8) {
        self.prefixEntry = prefixEntry
        self.keywordEntry = keywordEntry
        self.maxDepth = max(2, maxDepth)
    }
}

/// The palette's navigation rules: the scope graph and the entry gestures.
/// The state machine itself, `(state, event) -> (state', effects)`, runs in
/// Rust (cmux-palette-ranker src/nav, reached through `PaletteNavCore`);
/// rules: plans/cmux-next/palette-scopes.md section 4.3, invariants
/// (section 4.4) checked by that crate's property tests.
nonisolated public struct PaletteNavReducer: Sendable {
    public var graph: PaletteScopeGraph
    public var config: PaletteNavConfig

    public init(graph: PaletteScopeGraph, config: PaletteNavConfig = PaletteNavConfig()) {
        self.graph = graph
        self.config = config
    }
}
