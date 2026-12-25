import SwiftUI
import RoonSageCore

/// The switch between the lean iPhone shell and the classic one. Default on:
/// the classic shell stays one toggle away in Instellingen.
public enum SimpleUI {
    public static let storageKey = "ui.simpleIOS"
}

#if os(iOS)

// MARK: - Library store

/// The whole album and artist list, loaded ONCE per library state and kept for
/// the session.
///
/// The classic library fetched albums a page at a time with
/// `GROUP BY album_key ORDER BY … LIMIT ? OFFSET ?`. Every page re-scans and
/// re-sorts the entire `tracks` table, so page 40 costs as much as page 1 and
/// a fast scroll queues dozens of them. One query without OFFSET costs the
/// same as one page; after that, sorting and filtering ~20k structs in memory
/// is a few milliseconds — instant as you type.
@MainActor
@Observable
final class SimpleLibraryStore {
    private(set) var albums: [DatabaseManager.AlbumResult] = []
    private(set) var artists: [DatabaseManager.ArtistResult] = []
    private(set) var hasLoaded = false
    /// `trackCount` the current lists were built for; a sync that changes it
    /// triggers a reload (the classic overview kept showing stale totals).
    private var loadedForCount = -1

    /// Large enough to mean "everything"; the query has no OFFSET.
    private static let cap = 250_000

    func load(_ client: RoonClient) async {
        let count = client.trackCount
        guard count != loadedForCount else { return }
        // During a sync `trackCount` moves; `.task(id:)` cancels this call on
        // every change, so the short wait works as a debounce.
        if hasLoaded { try? await Task.sleep(for: .seconds(2)) }
        guard !Task.isCancelled else { return }
        let newAlbums = await client.searchAlbums(query: "", limit: Self.cap, offset: 0)
        guard !Task.isCancelled else { return }
        let newArtists = await client.searchArtists(query: "", limit: Self.cap, offset: 0)
        guard !Task.isCancelled else { return }
        albums = newAlbums
        artists = newArtists
        loadedForCount = count
        hasLoaded = true
    }
}

// MARK: - Root

/// Lean iPhone shell: Bibliotheek · Zoek · Meer, a mini-player, and the player
/// as a sheet. Nothing heavy is built until you ask for it — the power features
/// (stations, discover, lab, taste) live behind "Meer" and are constructed on
/// tap, not at launch.
@MainActor
struct SimpleRootView: View {
    @Environment(RoonClient.self) private var client
    @State private var store = SimpleLibraryStore()
    @State private var tab: SimpleTab = .library
    @State private var showPlayer = false
    @State private var playerPage = 0
    @State private var showSettings = false
    @State private var destination: SidebarItem?
    @AppStorage("lastZoneID") private var lastZoneID: String = ""
    @State private var didRestoreZone = false

    enum SimpleTab: Hashable { case library, mixes, search, more }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                SimpleLibraryView(store: store, showSettings: $showSettings)
                    .simpleDetailDestinations()
            }
            .nowPlayingBarDocked()
            .tabItem { Label { LT("nav.library") } icon: { Image(systemName: "square.stack") } }
            .tag(SimpleTab.library)

            NavigationStack {
                UnifiedMixesView(openSettings: { showSettings = true })
            }
            .nowPlayingBarDocked()
            .tabItem { Label { LT("unified.tabMixes") } icon: { Image(systemName: "wand.and.stars") } }
            .tag(SimpleTab.mixes)

            NavigationStack {
                SimpleSearchView()
                    .simpleDetailDestinations()
            }
            .nowPlayingBarDocked()
            .tabItem { Label { LT("nav.search") } icon: { Image(systemName: "magnifyingglass") } }
            .tag(SimpleTab.search)

            NavigationStack {
                SimpleMoreView(open: { destination = $0 }, showSettings: $showSettings)
            }
            .nowPlayingBarDocked()
            .tabItem { Label { LT("simple.more") } icon: { Image(systemName: "ellipsis.circle") } }
            .tag(SimpleTab.more)
        }
        .environment(\.navigateTo, NavigateAction { go(to: $0) })
        .task(id: client.trackCount) { await store.load(client) }
        .task {
            // Defer server /library pulls until Plex-first onboarding completes and Plex is not owning the library.
            if client.plexOnboardingDone, !client.plexIsLibrarySource,
               client.trackCount == 0, !client.isSyncing {
                _ = await client.autoSyncEverythingFromServer()
            }
        }
        .onChange(of: client.zones) { _, _ in restoreLastZoneOnce() }
        .sheet(isPresented: $showPlayer) { playerSheet }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sheet(item: $destination) { destinationSheet($0) }
    }

    /// Every navigation request from deeper views (mini-bar, empty states,
    /// player buttons) lands here.
    private func go(to item: SidebarItem) {
        switch item {
        case .nowPlaying:
            playerPage = 0; showPlayer = true
        case .queue:
            playerPage = 1; showPlayer = true
        case .library:
            tab = .library
        case .settings:
            showSettings = true
        default:
            destination = item
        }
    }

    private func restoreLastZoneOnce() {
        guard !didRestoreZone, !client.localOutputSelected,
              client.selectedZone == nil, !lastZoneID.isEmpty,
              client.zones.contains(where: { $0.id == lastZoneID })
        else { return }
        didRestoreZone = true
        client.selectZone(lastZoneID)
    }

    private var playerSheet: some View {
        NavigationStack {
            TabView(selection: $playerPage) {
                NowPlayingView().tag(0)
                QueueView()
                    .navigationBarTitleDisplayMode(.inline)
                    .tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .toolbar(.hidden, for: .navigationBar)
            .ignoresSafeArea(.keyboard)
        }
        .environment(\.navigateTo, NavigateAction { item in
            showPlayer = false
            go(to: item)
        })
        .environment(\.showQueue, { withAnimation(Motion.standard) { playerPage = 1 } })
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var settingsSheet: some View {
        NavigationStack {
            SettingsHomeView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(LS("lyrics.done")) { showSettings = false }
                    }
                }
        }
    }

    private func destinationSheet(_ item: SidebarItem) -> some View {
        NavigationStack {
            SidebarDestinationView(item: item)
                .ambientSurface()
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(LS("lyrics.done")) { destination = nil }
                    }
                }
        }
        .nowPlayingBarDocked()
        .environment(\.navigateTo, NavigateAction { next in
            destination = nil
            go(to: next)
        })
    }
}

private extension View {
    /// Album and artist pages, shared by the library and search stacks.
    func simpleDetailDestinations() -> some View {
        self
            .navigationDestination(for: DatabaseManager.AlbumResult.self) { AlbumDetailView(album: $0) }
            .navigationDestination(for: DatabaseManager.ArtistResult.self) { ArtistDetailView(artist: $0) }
    }
}

// MARK: - Library

@MainActor
struct SimpleLibraryView: View {
    @Environment(RoonClient.self) private var client
    let store: SimpleLibraryStore
    @Binding var showSettings: Bool

    enum Mode: String, CaseIterable, Identifiable {
        case albums, artists
        var id: String { rawValue }
    }
    enum Sort: String, CaseIterable, Identifiable {
        case artist, title, year
        var id: String { rawValue }
    }

    @AppStorage("simple.libraryMode") private var mode: Mode = .albums
    @AppStorage("simple.albumSort") private var sort: Sort = .artist
    @State private var filter = ""
    @State private var shownAlbums: [DatabaseManager.AlbumResult] = []
    @State private var shownArtists: [DatabaseManager.ArtistResult] = []

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: Spacing.md)]

    var body: some View {
        // No title: the tab already says Bibliotheek, and next to the output
        // picker, sort and gear the bar truncated it to "…".
        content
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic),
                        prompt: LS("simple.filterPrompt"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { OutputSelector() }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if mode == .albums {
                        Menu {
                            Picker(LS("simple.sort"), selection: $sort) {
                                Text(LS("simple.sortArtist")).tag(Sort.artist)
                                Text(LS("simple.sortTitle")).tag(Sort.title)
                                Text(LS("simple.sortYear")).tag(Sort.year)
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                        .accessibilityLabel(LS("simple.sort"))
                    }
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel(LS("nav.settings"))
                    .accessibilityIdentifier("gear.settings")
                }
            }
            .onChange(of: store.albums) { _, _ in rebuild() }
            .onChange(of: store.artists) { _, _ in rebuild() }
            .onChange(of: filter) { _, _ in rebuild() }
            .onChange(of: sort) { _, _ in rebuild() }
            .onAppear { if shownAlbums.isEmpty && shownArtists.isEmpty { rebuild() } }
    }

    @ViewBuilder
    private var content: some View {
        if !store.hasLoaded {
            ProgressView(LS("simple.loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.albums.isEmpty {
            emptyLibrary
        } else {
            // In the content, not the toolbar: on iOS 26+ the floating bar drops
            // a `.principal` item once leading and trailing items are present,
            // and the picker simply wasn't there.
            VStack(spacing: 0) {
                Picker(LS("nav.library"), selection: $mode) {
                    Text(LS("simple.albums")).tag(Mode.albums)
                    Text(LS("simple.artists")).tag(Mode.artists)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, Spacing.xs)
                switch mode {
                case .albums: albumGrid
                case .artists: artistList
                }
            }
        }
    }

    private var albumGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: Spacing.lg) {
                ForEach(shownAlbums) { album in
                    NavigationLink(value: album) { SimpleAlbumCell(album: album) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("simple.album")
                        .contextMenu { albumMenu(album) }
                }
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
        }
        .overlay { if shownAlbums.isEmpty { noMatches } }
    }

    private var artistList: some View {
        List(shownArtists) { artist in
            NavigationLink(value: artist) { SimpleArtistRow(artist: artist) }
                .accessibilityIdentifier("simple.artist")
        }
        .listStyle(.plain)
        .overlay { if shownArtists.isEmpty { noMatches } }
    }

    @ViewBuilder
    private func albumMenu(_ album: DatabaseManager.AlbumResult) -> some View {
        Button {
            Haptics.tap()
            Task { await client.playAlbums(albumKeys: [album.albumKey]) }
        } label: { Label(LS("simple.play"), systemImage: "play.fill") }
        Button {
            Haptics.tap()
            Task {
                let rows = await client.tracksForAlbum(album.albumKey)
                await client.queueToActiveOutput(rows.map(\.asTrackRecord), next: true)
            }
        } label: { Label(LS("simple.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button {
            Haptics.tap()
            Task {
                let rows = await client.tracksForAlbum(album.albumKey)
                await client.queueToActiveOutput(rows.map(\.asTrackRecord), next: false)
            }
        } label: { Label(LS("simple.addToQueue"), systemImage: "text.badge.plus") }
    }

    private var noMatches: some View {
        ContentUnavailableView.search(text: filter)
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label(LS("simple.emptyTitle"), systemImage: "music.note.house")
        } description: {
            Text(client.isSyncing ? LS("simple.emptySyncing") : LS("simple.emptyBody"))
        } actions: {
            if client.isSyncing {
                ProgressView()
            } else {
                Button(LS("simple.linkPlex")) { client.showPlexLinkSheet = true }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    /// Sort + filter in memory. Called on change, never from `body`, so a
    /// zone's per-second seek update can't make the grid re-sort.
    private func rebuild() {
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        var albums = store.albums
        if !q.isEmpty {
            albums = albums.filter {
                $0.album.localizedCaseInsensitiveContains(q)
                    || ($0.artist?.localizedCaseInsensitiveContains(q) ?? false)
            }
        }
        switch sort {
        case .artist:
            break   // the query already orders by artist, year, album
        case .title:
            albums.sort { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        case .year:
            albums.sort { ($0.year ?? 0) > ($1.year ?? 0) }
        }
        shownAlbums = albums
        shownArtists = q.isEmpty
            ? store.artists
            : store.artists.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }
}

private struct SimpleAlbumCell: View {
    let album: DatabaseManager.AlbumResult

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AlbumArtView(imageKey: album.imageKey, fillingWidth: 170, cornerRadius: Radius.md)
            Text(album.album)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(album.artist ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}

private struct SimpleArtistRow: View {
    let artist: DatabaseManager.ArtistResult

    var body: some View {
        HStack(spacing: Spacing.md) {
            AlbumArtView(imageKey: artist.imageKey, size: 44, cornerRadius: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name).lineLimit(1)
                Text(artist.albumCount == 1
                     ? LS("simple.oneAlbum")
                     : String(format: LS("simple.albumCount"), artist.albumCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Search

@MainActor
struct SimpleSearchView: View {
    @Environment(RoonClient.self) private var client
    @State private var searchMode: SearchMode = .library
    @State private var query = ""
    @State private var results: RoonClient.SearchResults?

    enum SearchMode: String, CaseIterable, Identifiable {
        case library, sonic
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker(LS("nav.search"), selection: $searchMode) {
                Text(LS("nav.library")).tag(SearchMode.library)
                Text(LS("unified.searchSonicTab")).tag(SearchMode.sonic)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.xs)

            if searchMode == .sonic {
                SonicSearchView()
            } else {
                librarySearchList
            }
        }
        .navigationTitle(LS("nav.search"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarLeading) { OutputSelector() } }
    }

    private var librarySearchList: some View {
        List {
            if let artists = results?.artists, !artists.isEmpty {
                Section(LS("simple.artists")) {
                    ForEach(artists) { artist in
                        NavigationLink(value: artist) { SimpleArtistRow(artist: artist) }
                    }
                }
            }
            if let albums = results?.albums, !albums.isEmpty {
                Section(LS("simple.albums")) {
                    ForEach(albums) { album in
                        NavigationLink(value: album) {
                            HStack(spacing: Spacing.md) {
                                AlbumArtView(imageKey: album.imageKey, size: 44, cornerRadius: Radius.sm)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.album).lineLimit(1)
                                    Text(album.artist ?? "").font(.caption)
                                        .foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            if let tracks = results?.tracks, !tracks.isEmpty {
                Section(LS("simple.tracks")) {
                    ForEach(tracks, id: \.id) { track in
                        trackRow(track)
                    }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: LS("simple.searchPrompt"))
        .overlay {
            if let results, results.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if query.isEmpty {
                ContentUnavailableView(LS("simple.searchEmptyTitle"),
                                       systemImage: "magnifyingglass",
                                       description: Text(LS("simple.searchEmptyBody")))
            }
        }
        // Debounce: `.task(id:)` cancels the previous run on every keystroke.
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else {
                results = nil; return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = await client.searchEverything(query: q)
            guard !Task.isCancelled else { return }
            results = found
        }
    }

    private func trackRow(_ track: TrackRecord) -> some View {
        Button {
            Haptics.tap()
            Task { await client.playToActiveOutput([track]) }
        } label: {
            HStack(spacing: Spacing.md) {
                AlbumArtView(imageKey: track.imageKey, size: 44, cornerRadius: Radius.sm)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).lineLimit(1)
                    Text([track.artist, track.album].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                Task { await client.queueToActiveOutput([track], next: true) }
            } label: { Label(LS("simple.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button {
                Task { await client.queueToActiveOutput([track], next: false) }
            } label: { Label(LS("simple.addToQueue"), systemImage: "text.badge.plus") }
        }
    }
}

// MARK: - More

/// The power features, one tap away and built only when opened.
@MainActor
struct SimpleMoreView: View {
    let open: (SidebarItem) -> Void
    @Binding var showSettings: Bool
    @AppStorage(SimpleUI.storageKey) private var simpleUI = true

    private let items: [SidebarItem] = [
        .playlists, .stationsHub, .discovery, .sonicSearch, .bookmarks, .tasteHub, .lab
    ]

    var body: some View {
        List {
            Section {
                NavigationLink {
                    UnifiedTasteInsightsView(openSettings: { showSettings = true })
                } label: {
                    Label {
                        Text(LS("unified.tasteInsightsTitle")).foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "chart.bar.xaxis").foregroundStyle(Color.roonGold)
                    }
                }
                ForEach(items) { item in
                    Button { open(item) } label: {
                        Label { Text(item.title).foregroundStyle(.primary) } icon: {
                            Image(systemName: item.icon).foregroundStyle(Color.roonGold)
                        }
                    }
                }
            }
            Section {
                Button { showSettings = true } label: {
                    Label { Text(LS("nav.settings")).foregroundStyle(.primary) } icon: {
                        Image(systemName: "gearshape").foregroundStyle(Color.roonGold)
                    }
                }
                Toggle(LS("settings.simpleUI"), isOn: $simpleUI)
            } footer: {
                Text(LS("settings.simpleUIFooter"))
            }
        }
        .navigationTitle(LS("simple.more"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

#endif
