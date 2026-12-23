import SwiftUI

/// Starred sessions, first in the sidebar. The section is not part of the
/// folder catalog, so it can be neither moved nor hidden; with no stars it is absent.
extension ChatSidebarView {
    var filteredFavorites: [FavoriteSession] {
        let favorites = SessionFavorites.shared
        guard navigation.filter == .all else { return [] }
        let query = navigation.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return favorites.items }
        return favorites.items.filter {
            favorites.title($0, sources: store.sessionDisplaySources).localizedCaseInsensitiveContains(query)
                || $0.folder.localizedCaseInsensitiveContains(query)
        }
    }

    func sidebarEntries(_ snapshot: ChatSidebarSnapshot) -> [SidebarFolderEntry] {
        let count = filteredFavorites.count
        let entries = folderEntries(snapshot)
        guard count > 0 else { return entries }
        return [.init(id: SidebarEntryIdentity.favorites, title: "Favorites", kind: .favorites, symbol: "star", count: count)] + entries
    }

    func favoriteRow(_ favorite: FavoriteSession, entry: String) -> some View {
        let id = ChatSidebarRowID.entryItem(entry: entry, item: favorite.id)
        return FavoriteSessionRow(store: store, favorite: favorite) { navigation.selection = id; openFavorite(favorite) }
            .id(id).overlay(focusBorder(id))
            .sidebarContextMenu(selected: focus == .folders && navigation.selection == id) {
                Button("Open") { openFavorite(favorite) }
                Button("Open folder") { NSWorkspace.shared.open(URL(fileURLWithPath: favorite.folder)) }
                Button("Remove from favorites") { SessionFavorites.shared.remove(favorite.key) }
            }
    }

    func openFavorite(_ favorite: FavoriteSession) {
        let store = store
        Task { await AllSessionsActions.activate(favorite, store: store, report: { store.favoriteErrors[favorite.id] = $0 }) }
    }

    func showFavoritesInAllSessions() {
        guard let tab = SupportTabs.shared.navigation.open(.allSessions, from: store), let state = tab.tabState else { return }
        SupportTabs.shared.showFavorites(state)
    }
}

struct FavoriteSessionRow: View {
    let store: WorkspaceStore
    let favorite: FavoriteSession
    let open: () -> Void

    /// Reads only conversation ids, so a busy tab's title changes do not redraw this list.
    private var openTab: Session? {
        _ = AgentMonitor.shared.windowGeneration
        for owner in AgentMonitor.shared.storesProvider() {
            if let tab = owner.allSessions.first(where: { SessionFavorites.key(of: $0) == favorite.key }) { return tab }
        }
        return nil
    }

    var body: some View {
        let title = SessionFavorites.shared.title(favorite, sources: store.sessionDisplaySources)
        let template = AgentTemplate.builtin(id: favorite.key.agentID)
        let state = openTab.map(AgentMonitor.state)
        VStack(alignment: .leading, spacing: 3) {
            Button(action: open) {
                HStack(spacing: 8) {
                    AgentIconView(asset: template?.iconAsset, fallbackSymbol: template?.symbol ?? "sparkles", size: 16).frame(width: 23)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(Theme.display(11)).lineLimit(1)
                        Text((favorite.folder as NSString).lastPathComponent).font(Theme.display(9))
                            .foregroundStyle(ChatAppearance.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let state { Circle().fill(agentAccent(state)).frame(width: 6, height: 6) }
                }.padding(.horizontal, 6).frame(height: 39).contentShape(Rectangle())
            }.buttonStyle(.plain).chatFocusRing()
                .help("\(singleLine(title))\n\((favorite.folder as NSString).abbreviatingWithTildeInPath)\n\(state == nil ? "Click to resume in a new tab" : "Click to go to its tab")")
                .accessibilityLabel("\(title), \(template?.title ?? favorite.key.agentID), \(state?.label ?? "not running")")
            if let error = store.favoriteErrors[favorite.id] {
                HStack(alignment: .top, spacing: 4) {
                    Text(error).font(Theme.display(10)).foregroundStyle(ChatAppearance.failure).fixedSize(horizontal: false, vertical: true)
                    Button { store.favoriteErrors[favorite.id] = nil } label: { Image(systemName: "xmark").font(.system(size: 8)) }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss")
                }.padding(.leading, 37).padding(.trailing, 6).padding(.bottom, 4)
            }
        }
    }
}
