import Foundation

public struct TerminalSessionID: Codable, Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

public struct TerminalTabID: Codable, Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

public struct TerminalWorkspaceLeafID: Codable, Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

public struct TerminalWorkspaceLeaf: Codable, Hashable, Sendable {
    public let id: TerminalWorkspaceLeafID
    public let sessionID: TerminalSessionID

    public init(id: TerminalWorkspaceLeafID = TerminalWorkspaceLeafID(), sessionID: TerminalSessionID = TerminalSessionID()) {
        self.id = id
        self.sessionID = sessionID
    }
}

public enum TerminalWorkspaceSplitOrientation: String, Codable, Hashable, Sendable {
    case vertical
    case horizontal
}

public indirect enum TerminalWorkspaceNode: Codable, Hashable, Sendable {
    case leaf(TerminalWorkspaceLeaf)
    case split(
        orientation: TerminalWorkspaceSplitOrientation,
        first: TerminalWorkspaceNode,
        second: TerminalWorkspaceNode
    )

    public var leafIDs: Set<TerminalWorkspaceLeafID> {
        switch self {
        case let .leaf(leaf):
            return [leaf.id]
        case let .split(_, first, second):
            return first.leafIDs.union(second.leafIDs)
        }
    }

    public var sessionIDs: Set<TerminalSessionID> {
        switch self {
        case let .leaf(leaf):
            return [leaf.sessionID]
        case let .split(_, first, second):
            return first.sessionIDs.union(second.sessionIDs)
        }
    }

    public var onlyLeafID: TerminalWorkspaceLeafID {
        guard case let .leaf(leaf) = self else {
            preconditionFailure("onlyLeafID is only valid for a leaf node")
        }
        return leaf.id
    }

    public var onlySessionID: TerminalSessionID {
        guard case let .leaf(leaf) = self else {
            preconditionFailure("onlySessionID is only valid for a leaf node")
        }
        return leaf.sessionID
    }

    func replacingLeaf(
        id: TerminalWorkspaceLeafID,
        with replacement: TerminalWorkspaceNode
    ) -> (node: TerminalWorkspaceNode, replaced: Bool) {
        switch self {
        case let .leaf(leaf):
            guard leaf.id == id else { return (self, false) }
            return (replacement, true)
        case let .split(orientation, first, second):
            let replacedFirst = first.replacingLeaf(id: id, with: replacement)
            if replacedFirst.replaced {
                return (.split(orientation: orientation, first: replacedFirst.node, second: second), true)
            }
            let replacedSecond = second.replacingLeaf(id: id, with: replacement)
            return (
                .split(orientation: orientation, first: first, second: replacedSecond.node),
                replacedSecond.replaced
            )
        }
    }
}

public struct TerminalWorkspaceTab: Codable, Hashable, Sendable {
    public let id: TerminalTabID
    public let root: TerminalWorkspaceNode

    public init(id: TerminalTabID = TerminalTabID(), root: TerminalWorkspaceNode) {
        self.id = id
        self.root = root
    }
}

public struct TerminalWorkspaceState: Codable, Hashable, Sendable {
    public let tabs: [TerminalWorkspaceTab]
    public let selectedTabID: TerminalTabID
    public let focusedLeafID: TerminalWorkspaceLeafID

    public static let initial = TerminalWorkspaceState(
        tabs: [TerminalWorkspaceTab(root: .leaf(TerminalWorkspaceLeaf()))],
        selectedTabID: nil,
        focusedLeafID: nil
    )

    public init(
        tabs: [TerminalWorkspaceTab],
        selectedTabID: TerminalTabID? = nil,
        focusedLeafID: TerminalWorkspaceLeafID? = nil
    ) {
        precondition(!tabs.isEmpty, "a workspace must contain at least one tab")
        let selectedTabID = selectedTabID ?? tabs[0].id
        let selectedTab = tabs.first { $0.id == selectedTabID }
        precondition(selectedTab != nil, "selected tab must belong to the workspace")
        let focusedLeafID = focusedLeafID ?? selectedTab!.root.leafIDs.first!
        precondition(selectedTab!.root.leafIDs.contains(focusedLeafID), "focused leaf must belong to selected tab")
        precondition(tabs.map(\ .id).count == Set(tabs.map(\ .id)).count, "tab IDs must be unique")
        let allLeafIDs = tabs.flatMap { $0.root.leafIDs }
        precondition(allLeafIDs.count == Set(allLeafIDs).count, "leaf IDs must be unique")
        self.tabs = tabs
        self.selectedTabID = selectedTabID
        self.focusedLeafID = focusedLeafID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let tabs = try container.decode([TerminalWorkspaceTab].self, forKey: .tabs)
        let selectedTabID = try container.decode(TerminalTabID.self, forKey: .selectedTabID)
        let focusedLeafID = try container.decode(TerminalWorkspaceLeafID.self, forKey: .focusedLeafID)
        self.init(tabs: tabs, selectedTabID: selectedTabID, focusedLeafID: focusedLeafID)
    }

    public var isValid: Bool {
        guard !tabs.isEmpty,
              tabs.map(\ .id).count == Set(tabs.map(\ .id)).count,
              let selectedTab = tabs.first(where: { $0.id == selectedTabID }) else { return false }
        let leafIDs = tabs.flatMap { $0.root.leafIDs }
        return leafIDs.count == Set(leafIDs).count && selectedTab.root.leafIDs.contains(focusedLeafID)
    }

    public func newTab(
        tabID: TerminalTabID = TerminalTabID(),
        sessionID: TerminalSessionID = TerminalSessionID(),
        leafID: TerminalWorkspaceLeafID = TerminalWorkspaceLeafID()
    ) -> TerminalWorkspaceState {
        let tab = TerminalWorkspaceTab(id: tabID, root: .leaf(TerminalWorkspaceLeaf(id: leafID, sessionID: sessionID)))
        return TerminalWorkspaceState(tabs: tabs + [tab], selectedTabID: tabID, focusedLeafID: leafID)
    }

    public func splitRight(
        sessionID: TerminalSessionID = TerminalSessionID(),
        leafID: TerminalWorkspaceLeafID = TerminalWorkspaceLeafID()
    ) -> TerminalWorkspaceState {
        split(.vertical, sessionID: sessionID, leafID: leafID)
    }

    public func splitBottom(
        sessionID: TerminalSessionID = TerminalSessionID(),
        leafID: TerminalWorkspaceLeafID = TerminalWorkspaceLeafID()
    ) -> TerminalWorkspaceState {
        split(.horizontal, sessionID: sessionID, leafID: leafID)
    }

    private func split(
        _ orientation: TerminalWorkspaceSplitOrientation,
        sessionID: TerminalSessionID,
        leafID: TerminalWorkspaceLeafID
    ) -> TerminalWorkspaceState {
        let replacement = TerminalWorkspaceNode.split(
            orientation: orientation,
            first: .leaf(TerminalWorkspaceLeaf(id: focusedLeafID, sessionID: sessionIDForFocusedLeaf)),
            second: .leaf(TerminalWorkspaceLeaf(id: leafID, sessionID: sessionID))
        )
        let updatedTabs = tabs.map { tab in
            guard tab.id == selectedTabID else { return tab }
            let result = tab.root.replacingLeaf(id: focusedLeafID, with: replacement)
            precondition(result.replaced, "focused leaf must belong to selected tab")
            return TerminalWorkspaceTab(id: tab.id, root: result.node)
        }
        return TerminalWorkspaceState(tabs: updatedTabs, selectedTabID: selectedTabID, focusedLeafID: leafID)
    }

    private var sessionIDForFocusedLeaf: TerminalSessionID {
        func find(in node: TerminalWorkspaceNode) -> TerminalSessionID? {
            switch node {
            case let .leaf(leaf):
                return leaf.id == focusedLeafID ? leaf.sessionID : nil
            case let .split(_, first, second):
                return find(in: first) ?? find(in: second)
            }
        }
        return find(in: tabs.first { $0.id == selectedTabID }!.root)!
    }
}
