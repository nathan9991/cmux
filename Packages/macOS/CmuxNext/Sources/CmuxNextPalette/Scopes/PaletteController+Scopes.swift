import CmuxNextActions
import CmuxNextDesign

/// The scope graph and the scope prototypes of the palette
/// (plans/cmux-next/palette-scopes.md sections 3.5 and 7).
extension PaletteController {
    /// Reads the scope prototypes (Debug Settings) and the sources into the
    /// model's scope graph. Runs on every open, so a changed tunable
    /// applies on the next open.
    func configureScopes() {
        configureScopes(entry: PaletteTunables.scopeEntry.value, chip: PaletteTunables.scopeChip.value,
                        itemActions: PaletteTunables.itemActions.value)
        applyRankSettings()
        // A setting's write lands after its row's command returned: the open page shows it then.
        sources.settings?.observeChanges { [weak self] in
            guard let self, self.isVisible else { return }
            self.model.reload()
        }
        // The same for an on/off command whose setting's write lands after its row ran (Chat Minimap).
        registry.paletteStateDidChange = { [weak self] in
            guard let self, self.isVisible else { return }
            self.model.reload()
        }
    }

    /// Reads the user's aliases and pins (cmux.json), with the built-in aliases, into the searcher. A change ranks the empty
    /// query again: the last rank kept for the next open was ranked with the old pins.
    private func applyRankSettings() {
        var settings = (sources.rankSettings?() ?? PaletteRankSettings()).addingBuiltInAliases()
        // The experiments change the look, not the rank: flipping one never ranks the empty query again.
        let experiments = sources.experiments?() ?? settings.experiments
        settings.experiments = PaletteExperiments()
        let changed = model.searcher.rankSettings.withLock { current in
            defer { current = settings }
            return current != settings
        }
        if changed { model.frecencyRevision += 1 }
        model.remembersSearches = settings.remembersSearches
        if model.experiments != experiments { model.experiments = experiments }
    }

    /// The scope a run of `id` opens (`PaletteScopeDescriptor.openAction`): Toggle Setting opens
    /// Settings. Nil when no scope names the action.
    func scope(openedBy id: ActionID) -> PaletteScopeID? {
        configureScopes()
        let action = registry.canonicalID(for: id).rawValue
        let graph = model.navigation.graph
        return graph.order.first { graph.scopes[$0]?.openAction == action }
    }

    func configureScopes(entry: PaletteScopeEntryStyle, chip: PaletteScopeChipStyle, itemActions: PaletteItemActionsStyle) {
        let config = PaletteNavConfig(prefixEntry: entry.prefixEntry, keywordEntry: entry.keywordEntry)
        var scopes = PaletteScopeDescriptor.builtIns(
            tabs: sources.tabs != nil || sources.actionPages["tab.search"] != nil,
            workspaces: sources.workspaces != nil, settings: sources.settings != nil)
        scopes += sources.scopes.map(\.descriptor)
        // A user-assigned prefix replaces the scope's default and wins over any other scope's
        // (decision D-PS4): applied by the graph's registration in Rust.
        let graph = PaletteScopeGraph(root: PaletteScopeDescriptor.paletteRoot, scopes: scopes,
                                      assigned: sources.scopePrefixes?() ?? [:])
        model.navigation = PaletteNavReducer(graph: graph, config: config)
        model.itemActionsAsScope = itemActions == .scope
        model.chipStyle = chip
        model.scopeEntry = entry
    }
}
