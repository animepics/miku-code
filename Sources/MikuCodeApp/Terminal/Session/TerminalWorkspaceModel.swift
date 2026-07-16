import Foundation
import SwiftUI

@MainActor
protocol TerminalWorkspaceSession: AnyObject {
    func start()
    func stop()
    func sendRawInput(_ data: Data)
}

@MainActor
protocol TerminalWorkspaceSessionFactory {
    func makeSession() -> any TerminalWorkspaceSession

    func makeSession(persistence: TerminalSessionPersistence) -> any TerminalWorkspaceSession
}

extension TerminalWorkspaceSessionFactory {
    func makeSession(persistence: TerminalSessionPersistence) -> any TerminalWorkspaceSession {
        makeSession()
    }
}

@MainActor
private struct DefaultTerminalWorkspaceSessionFactory: TerminalWorkspaceSessionFactory {
    func makeSession() -> any TerminalWorkspaceSession {
        TerminalSessionModel()
    }

    func makeSession(persistence: TerminalSessionPersistence) -> any TerminalWorkspaceSession {
        TerminalSessionModel(persistence: persistence)
    }
}

@MainActor
final class TerminalWorkspaceModel: ObservableObject {
    @Published private(set) var state: TerminalWorkspaceState

    private let sessionFactory: any TerminalWorkspaceSessionFactory
    private let persistence: TerminalWorkspacePersistence
    private var sessions: [TerminalWorkspaceLeafID: any TerminalWorkspaceSession] = [:]
    private var isRunning = false

    init(
        state: TerminalWorkspaceState? = nil,
        sessionFactory: any TerminalWorkspaceSessionFactory = DefaultTerminalWorkspaceSessionFactory(),
        persistence: TerminalWorkspacePersistence = TerminalWorkspacePersistence()
    ) {
        self.persistence = persistence
        if let state {
            self.state = state
        } else {
            do {
                self.state = try persistence.load() ?? .initial
            } catch {
                Self.reportPersistenceError("load", error: error)
                self.state = .initial
            }
        }
        self.sessionFactory = sessionFactory
        for tab in self.state.tabs {
            for leafID in tab.root.leafIDs {
                let sessionID = sessionID(for: leafID, in: tab.root)
                sessions[leafID] = sessionFactory.makeSession(
                    persistence: persistence.sessionPersistence(for: sessionID)
                )
            }
        }
    }

    var selectedTab: TerminalWorkspaceTab? {
        state.tabs.first { $0.id == state.selectedTabID }
    }

    var focusedLeafID: TerminalWorkspaceLeafID {
        state.focusedLeafID
    }

    var focusedSession: (any TerminalWorkspaceSession)? {
        session(for: state.focusedLeafID)
    }

    func session(for leafID: TerminalWorkspaceLeafID) -> (any TerminalWorkspaceSession)? {
        sessions[leafID]
    }

    @discardableResult
    func createTab() -> TerminalTabID {
        let tabID = TerminalTabID()
        let leafID = TerminalWorkspaceLeafID()
        state = state.newTab(tabID: tabID, leafID: leafID)
        registerSession(for: leafID)
        startIfRunning(leafID: leafID)
        return tabID
    }

    func selectTab(_ tabID: TerminalTabID) {
        guard let tab = state.tabs.first(where: { $0.id == tabID }) else { return }
        state = TerminalWorkspaceState(
            tabs: state.tabs,
            selectedTabID: tabID,
            focusedLeafID: tab.root.leafIDs.first!
        )
    }

    func focus(_ leafID: TerminalWorkspaceLeafID) {
        guard let tab = selectedTab, tab.root.leafIDs.contains(leafID) else { return }
        state = TerminalWorkspaceState(
            tabs: state.tabs,
            selectedTabID: state.selectedTabID,
            focusedLeafID: leafID
        )
    }

    @discardableResult
    func splitRight() -> TerminalWorkspaceLeafID {
        split { state, sessionID, leafID in
            state.splitRight(sessionID: sessionID, leafID: leafID)
        }
    }

    @discardableResult
    func splitBottom() -> TerminalWorkspaceLeafID {
        split { state, sessionID, leafID in
            state.splitBottom(sessionID: sessionID, leafID: leafID)
        }
    }

    func startAllSessions() {
        isRunning = true
        sessions.values.forEach { $0.start() }
    }

    func stopAllSessions() {
        sessions.values.forEach { $0.stop() }
        isRunning = false
        saveWorkspace()
    }

    func sendRawInput(_ data: Data, to leafID: TerminalWorkspaceLeafID) {
        sessions[leafID]?.sendRawInput(data)
    }

    private func split(
        _ operation: (TerminalWorkspaceState, TerminalSessionID, TerminalWorkspaceLeafID) -> TerminalWorkspaceState
    ) -> TerminalWorkspaceLeafID {
        let leafID = TerminalWorkspaceLeafID()
        state = operation(state, newSessionID(), leafID)
        registerSession(for: leafID)
        startIfRunning(leafID: leafID)
        return leafID
    }

    private func registerSession(for leafID: TerminalWorkspaceLeafID) {
        precondition(sessions[leafID] == nil, "each workspace leaf must own one session")
        let sessionID = sessionID(for: leafID, in: selectedTab!.root)
        sessions[leafID] = sessionFactory.makeSession(
            persistence: persistence.sessionPersistence(for: sessionID)
        )
    }

    private func startIfRunning(leafID: TerminalWorkspaceLeafID) {
        guard isRunning else { return }
        sessions[leafID]?.start()
    }

    private func saveWorkspace() {
        do {
            try persistence.save(state)
        } catch {
            Self.reportPersistenceError("save", error: error)
        }
    }

    private func newSessionID() -> TerminalSessionID {
        var sessionID = TerminalSessionID()
        while state.tabs.flatMap({ $0.root.sessionIDs }).contains(sessionID) {
            sessionID = TerminalSessionID()
        }
        return sessionID
    }

    private func sessionID(for leafID: TerminalWorkspaceLeafID, in node: TerminalWorkspaceNode) -> TerminalSessionID {
        switch node {
        case let .leaf(leaf):
            precondition(leaf.id == leafID, "leaf must belong to the node")
            return leaf.sessionID
        case let .split(_, first, second):
            if first.leafIDs.contains(leafID) { return sessionID(for: leafID, in: first) }
            return sessionID(for: leafID, in: second)
        }
    }

    private static func reportPersistenceError(_ operation: String, error: Error) {
        FileHandle.standardError.write(Data("[miku] Terminal workspace \(operation) failed: \(error)\n".utf8))
    }
}

extension TerminalSessionModel: TerminalWorkspaceSession {}
