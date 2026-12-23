import Foundation
import Observation

/// What a favorite needs to be listed and launched on its own, before the
/// catalog has scanned anything and after the transcript has left it.
struct FavoriteSession: Codable, Equatable, Identifiable, Sendable {
    var key: SessionNameKey
    var title: String
    var folder: String
    var addedAt: Date
    var id: String { "\(key.agentID):\(key.conversationID)" }
    var record: AgentSessionRecord {
        .init(agentId: key.agentID, conversationId: key.conversationID, title: title,
              cwd: URL(fileURLWithPath: folder), lastActivity: addedAt)
    }
}

/// The starred conversations, shared by every window. Newest star first.
@MainActor @Observable
final class SessionFavorites {
    static let shared = SessionFavorites(defaults: .standard)
    static let storageKey = "AgentPad.favoriteSessions.v1"
    private(set) var items: [FavoriteSession]
    private(set) var keys: Set<SessionNameKey>
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let saved = defaults?.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([FavoriteSession].self, from: $0) } ?? []
        items = saved; keys = Set(saved.map(\.key))
    }

    func contains(_ key: SessionNameKey) -> Bool { keys.contains(key) }

    func add(_ key: SessionNameKey, title: String, folder: URL) {
        guard !key.conversationID.isEmpty, !keys.contains(key) else { return }
        items.insert(.init(key: key, title: title, folder: folder.path, addedAt: Date()), at: 0)
        save()
    }

    func remove(_ key: SessionNameKey) {
        guard keys.contains(key) else { return }
        items.removeAll { $0.key == key }
        save()
    }

    func toggle(_ key: SessionNameKey, title: String, folder: URL) {
        if contains(key) { remove(key) } else { add(key, title: title, folder: folder) }
    }

    private func save() {
        keys = Set(items.map(\.key))
        if let data = try? JSONEncoder().encode(items) { defaults?.set(data, forKey: Self.storageKey) }
    }
}

extension SessionFavorites {
    /// The current name of a favorite: Rename, then the catalog, then the name it was starred with.
    func title(_ favorite: FavoriteSession, sources: SessionDisplayMetadata.Sources = .init()) -> String {
        let key = favorite.key
        let binding = sources.profiles.binding(agentID: key.agentID, conversationID: key.conversationID)?.record
        return SessionDisplayMetadata.resolve(catalog: sources.catalog.record(for: key), binding: binding,
            live: .init(templateTitle: AgentTemplate.builtin(id: key.agentID)?.title,
                        explicitName: sources.names.values[key], cachedTitle: favorite.title),
            folderName: URL(fileURLWithPath: favorite.folder).lastPathComponent).title
    }

    /// Only tabs whose conversation can be resumed on this Mac can be starred.
    static func key(of tab: Session) -> SessionNameKey? {
        guard !tab.displayAgent.isShell, tab.effectiveRemoteHost == nil,
              AgentSessionScanner.supportedAgentIds.contains(tab.displayAgent.rosterId),
              let id = tab.conversationId ?? tab.resumedConversationId else { return nil }
        return SessionNameKey(tab.displayAgent.rosterId, id)
    }
}
