public import Foundation

/// Every palette scope and how scopes enter each other: which prefix or
/// keyword enters which child from a given parent. Immutable; the reducer
/// reads it as its environment. Registration (collisions, invalid prefixes,
/// the user's prefix assignments) runs in Rust (cmux-palette-ranker
/// src/nav/graph.rs, `PaletteNavCore.registerGraph`); this is its answer.
nonisolated public struct PaletteScopeGraph: Sendable {
    /// Why a descriptor was left out of the graph.
    public enum Problem: Hashable, Sendable {
        /// The root id is reserved for the full palette.
        case reservedID(PaletteScopeID)
        case duplicateID(PaletteScopeID)
        /// A prefix must be one punctuation or symbol character.
        case invalidPrefix(PaletteScopeID, String)
        /// Two scopes enterable from the same parent share a prefix; the
        /// later one loses its prefix.
        case prefixCollision(PaletteScopeID, with: PaletteScopeID, prefix: String)
        /// Two scopes enterable from the same parent share a keyword; the
        /// later one loses that keyword.
        case keywordCollision(PaletteScopeID, with: PaletteScopeID, keyword: String)
    }

    public let root: PaletteScopeDescriptor
    public private(set) var scopes: [PaletteScopeID: PaletteScopeDescriptor] = [:]
    /// Scopes in registration order (the scope list, `palette.scopes`).
    public private(set) var order: [PaletteScopeID] = []
    public private(set) var problems: [Problem] = []

    /// Registers `descriptors` in order. A later descriptor that collides
    /// with an earlier one keeps its id but loses the colliding prefix or
    /// keyword (user assignments are registered first, so they win).
    /// `assigned` holds the user's prefix choices (`palette.scopes."<id>".prefix`,
    /// nil removes one), applied first: the user's choice wins (decision D-PS4).
    public init(root: PaletteScopeDescriptor, scopes descriptors: [PaletteScopeDescriptor],
                assigned: [PaletteScopeID: String?] = [:]) {
        let registered = PaletteNavCore.registerGraph(root: root, scopes: descriptors, assigned: assigned)
        self.root = registered.root
        for descriptor in registered.scopes {
            scopes[descriptor.id] = descriptor
            order.append(descriptor.id)
        }
        problems = registered.problems
    }

    public func descriptor(_ id: PaletteScopeID) -> PaletteScopeDescriptor? {
        id == .root ? root : scopes[id]
    }

    public func contains(_ id: PaletteScopeID) -> Bool { id == .root || scopes[id] != nil }

    /// The scope whose keyword equals `text` (trimmed, case-insensitive)
    /// from `parent`.
    public func child(of parent: PaletteScopeID, keyword text: String) -> PaletteScopeDescriptor? {
        let keyword = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !keyword.isEmpty else { return nil }
        return order.lazy.compactMap { self.scopes[$0] }.first { $0.keywords.contains(keyword) && $0.parents.allows(parent) }
    }

    /// Scopes enterable from `parent`, in registration order.
    public func children(of parent: PaletteScopeID) -> [PaletteScopeDescriptor] {
        order.compactMap { scopes[$0] }.filter { $0.parents.allows(parent) }
    }
}
