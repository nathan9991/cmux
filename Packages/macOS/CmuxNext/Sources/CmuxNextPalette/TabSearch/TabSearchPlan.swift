public import Foundation

/// One row of Search Tabs before it becomes a palette item: its section,
/// the text it shows and the text it matches. Pure data.
public nonisolated struct TabSearchRow: Sendable, Hashable {
    public var entry: TabSearchEntry
    public var section: TabSearchSection
    public var title: String
    public var subtitle: String?
    public var accessory: String?
    /// Matched after the title: URL, full directory, process, workspace,
    /// machine and kind.
    public var keywords: [String]
    /// Ranking boost for a typed query: recent tabs win ties.
    public var rankBias: Int
    /// Listed before the user types (older closed tabs only match a query).
    public var isVisibleWhenQueryEmpty: Bool
}

/// A titled group of Search Tabs rows. `order` keeps open tabs above closed
/// ones for every query (`PalettePageSpec.keepsSectionOrder`).
public nonisolated struct TabSearchSection: Sendable, Hashable {
    public var id: String
    public var title: String
    public var order: Int

    public static let closedOrder = 1_000_000
}

/// Builds the Search Tabs rows from entries (the provider, the control
/// method and the tests share it). The rules run in Rust
/// (cmux-palette-ranker src/tab_search.rs, `tabSearchRows` through
/// `PaletteNavCore`): open tabs first, by last use with the current tab on
/// top (`recent`, `compact`; the page then selects the second row, so Return
/// switches back) or by window and workspace in layout order (`grouped`);
/// recently closed tabs follow, newest first, 10 listed before typing (5
/// compact) and 50 for a query. This side passes the platform text: a closed
/// tab's relative time, the abbreviated folder and the URL's host.
public nonisolated enum TabSearchPlan {
    public static func rows(_ entries: [TabSearchEntry], style: TabSearchStyle, now: Date) -> [TabSearchRow] {
        let request: [String: Any] = [
            "op": "tabSearchRows",
            "style": style.rawValue,
            "strings": [
                "current": PaletteStrings.current,
                "untitled": PaletteStrings.tabSearchUntitled,
                "openSection": PaletteStrings.tabSearchOpenSection,
                "closedSection": PaletteStrings.tabSearchClosedSection,
                "kindTerminal": PaletteStrings.tabSearchKindTerminal,
                "kindBrowser": PaletteStrings.tabSearchKindBrowser,
                "kindTab": PaletteStrings.tabKeyword,
            ],
            "entries": entries.map { entry($0, now: now) },
        ]
        guard let answer = PaletteNavCore.answer(request) as? [String: Any],
              let rows = answer["rows"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let index = row["entry"] as? Int, entries.indices.contains(index),
                  let section = row["section"] as? [String: Any] else { return nil }
            return TabSearchRow(
                entry: entries[index],
                section: TabSearchSection(id: section["id"] as? String ?? "", title: section["title"] as? String ?? "",
                                          order: section["order"] as? Int ?? 0),
                title: row["title"] as? String ?? "", subtitle: row["subtitle"] as? String,
                accessory: row["accessory"] as? String, keywords: row["keywords"] as? [String] ?? [],
                rankBias: row["rankBias"] as? Int ?? 0,
                isVisibleWhenQueryEmpty: row["isVisibleWhenQueryEmpty"] as? Bool ?? true)
        }
    }

    /// The row the page selects before the user types: the second one when
    /// the first is the current tab and another open tab follows.
    public static func emptyQuerySelection(_ rows: [TabSearchRow]) -> Int {
        let open = rows.filter { !$0.entry.isClosed }
        guard open.count > 1, rows.first?.entry.isCurrent == true else { return 0 }
        return 1
    }

    /// One entry as the Rust rows read it, with its platform text.
    private static func entry(_ entry: TabSearchEntry, now: Date) -> [String: Any] {
        func optional(_ value: String?) -> Any { value.map { $0 as Any } ?? NSNull() }
        var json: [String: Any] = [
            "id": entry.id, "kind": entry.kind.rawValue, "title": entry.title, "url": optional(entry.url),
            "cwd": optional(entry.cwd), "process": optional(entry.process), "workspaceID": optional(entry.workspaceID),
            "workspaceTitle": optional(entry.workspaceTitle), "windowTitle": optional(entry.windowTitle),
            "machine": optional(entry.machine), "order": entry.order, "isClosed": entry.isClosed,
            "isCurrent": entry.isCurrent, "host": optional(entry.host),
        ]
        if let lastUsed = entry.lastUsed { json["lastUsed"] = lastUsed.timeIntervalSinceReferenceDate }
        if let cwd = entry.cwd, !cwd.isEmpty {
            json["folder"] = abbreviatePath(cwd)
            json["folderName"] = (cwd as NSString).lastPathComponent
        }
        if case .closed(let closedAt) = entry.state { json["closedText"] = relative(closedAt, now: now) }
        return json
    }

    static func relative(_ date: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        // "now" for a tab closed this second, never "in 0s".
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }
}
