import SwiftUI
import RoonSageCore
#if canImport(UIKit)
import UIKit
#endif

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
    @Namespace private var zoomNS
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
                SimpleLibraryView(store: store, showSettings: $showSettings, zoom: zoomNS)
                    .simpleDetailDestinations(zoom: zoomNS)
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
        PlayerPager(page: $playerPage)
            .environment(\.navigateTo, NavigateAction { item in
                showPlayer = false
                go(to: item)
            })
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
    func simpleDetailDestinations(zoom: Namespace.ID? = nil) -> some View {
        self
            .navigationDestination(for: DatabaseManager.AlbumResult.self) {
                AlbumDetailView(album: $0).simpleZoomDestination(id: $0.albumKey, in: zoom)
            }
            .navigationDestination(for: DatabaseManager.ArtistResult.self) { ArtistDetailView(artist: $0) }
    }
}

// MARK: - Zoom transition (iOS 18+)

private extension View {
    /// Album cover as the source of the zoom into its page.
    @ViewBuilder
    func simpleZoomSource(id: String, in ns: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let ns {
            self.matchedTransitionSource(id: id, in: ns)
        } else {
            self
        }
    }

    @ViewBuilder
    func simpleZoomDestination(id: String, in ns: Namespace.ID?) -> some View {
        if #available(iOS 18.0, *), let ns {
            self.navigationTransition(.zoom(sourceID: id, in: ns))
        } else {
            self
        }
    }
}

/// A small press-in so a tap answers before the page does.
private struct SimplePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : Motion.quick, value: configuration.isPressed)
    }
}

// MARK: - Library

@MainActor
struct SimpleLibraryView: View {
    @Environment(RoonClient.self) private var client
    let store: SimpleLibraryStore
    @Binding var showSettings: Bool
    var zoom: Namespace.ID?

    enum Mode: String, CaseIterable, Identifiable {
        case albums, artists
        var id: String { rawValue }
    }
    enum Sort: String, CaseIterable, Identifiable {
        case artist, title, year
        var id: String { rawValue }
    }

    /// What the grid and list show; built off the main actor.
    private struct Shown: Sendable {
        var albums: [DatabaseManager.AlbumResult] = []
        var artists: [DatabaseManager.ArtistResult] = []
        /// Letters that start at least one artist, "#" last.
        var letters: [String] = []
        var firstArtistID: [String: String] = [:]
    }

    @AppStorage("simple.libraryMode") private var mode: Mode = .albums
    @AppStorage("simple.albumSort") private var sort: Sort = .artist
    @State private var filter = ""
    @State private var shown = Shown()
    @State private var computed = false
    @State private var rebuildTask: Task<Void, Never>?
    @State private var recent: [DatabaseManager.AlbumResult] = []
    @State private var lastTick = ""
    @State private var ticker = UISelectionFeedbackGenerator()

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: Spacing.md)]

    private var isFiltering: Bool {
        !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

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
                            Image(systemName: "arrow.up.arrow.down").tappable44()
                        }
                        .accessibilityLabel(LS("simple.sort"))
                    }
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape").tappable44()
                    }
                    .accessibilityLabel(LS("nav.settings"))
                    .accessibilityIdentifier("gear.settings")
                }
            }
            .onChange(of: store.albums) { _, _ in scheduleRebuild(debounce: false) }
            .onChange(of: store.artists) { _, _ in scheduleRebuild(debounce: false) }
            .onChange(of: filter) { _, _ in scheduleRebuild(debounce: true) }
            .onChange(of: sort) { _, _ in scheduleRebuild(debounce: false) }
            .onAppear { if !computed { scheduleRebuild(debounce: false) } }
            .task(id: store.albums.count) { await loadRecent() }
    }

    @ViewBuilder
    private var content: some View {
        if !store.hasLoaded || (!store.albums.isEmpty && !computed) {
            SimpleAlbumSkeleton()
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
            if !isFiltering && !recent.isEmpty { recentRail }
            LazyVGrid(columns: columns, spacing: Spacing.lg) {
                ForEach(shown.albums) { album in
                    NavigationLink(value: album) { SimpleAlbumCell(album: album, zoom: zoom) }
                        .buttonStyle(SimplePressStyle())
                        .accessibilityIdentifier("simple.album")
                        .contextMenu { albumMenu(album) }
                }
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
        }
        .overlay { if shown.albums.isEmpty { noMatches } }
    }

    private var recentRail: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(LS("library.recentlyPlayedShelf"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Spacing.md)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Spacing.md) {
                    ForEach(recent) { album in
                        NavigationLink(value: album) { SimpleAlbumCell(album: album, zoom: nil) }
                            .buttonStyle(SimplePressStyle())
                            .frame(width: 124)
                    }
                }
                .padding(.horizontal, Spacing.md)
            }
        }
        .padding(.top, Spacing.sm)
    }

    private var artistList: some View {
        ScrollViewReader { proxy in
            List(shown.artists) { artist in
                NavigationLink(value: artist) { SimpleArtistRow(artist: artist) }
                    .accessibilityIdentifier("simple.artist")
            }
            .listStyle(.plain)
            .contentMargins(.trailing, showsJumpStrip ? Spacing.xl : 0, for: .scrollContent)
            .overlay(alignment: .trailing) { if showsJumpStrip { jumpStrip(proxy) } }
            .overlay { if shown.artists.isEmpty { noMatches } }
        }
    }

    private var showsJumpStrip: Bool {
        !isFiltering && shown.artists.count > 20 && shown.letters.count > 1
    }

    /// A thumb-sized A to Z strip. Drag along it; each new letter ticks.
    private func jumpStrip(_ proxy: ScrollViewProxy) -> some View {
        GeometryReader { geo in
            let letters = shown.letters
            let step = geo.size.height / CGFloat(max(letters.count, 1))
            VStack(spacing: 0) {
                ForEach(letters, id: \.self) { letter in
                    Text(letter)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.roonGold)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 44)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard !letters.isEmpty, step > 0 else { return }
                        let i = min(max(Int(drag.location.y / step), 0), letters.count - 1)
                        jump(to: letters[i], proxy)
                    }
                    .onEnded { _ in lastTick = "" }
            )
        }
        .frame(width: 44)
        .padding(.vertical, Spacing.lg)
        // VoiceOver users have the list's own scrolling and rotor.
        .accessibilityHidden(true)
    }

    private func jump(to letter: String, _ proxy: ScrollViewProxy) {
        guard letter != lastTick, let id = shown.firstArtistID[letter] else { return }
        lastTick = letter
        ticker.selectionChanged()
        proxy.scrollTo(id, anchor: .top)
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

    /// Hidden until the first rebuild has run, so the empty state never flashes.
    @ViewBuilder
    private var noMatches: some View {
        if computed { ContentUnavailableView.search(text: filter) }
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

    // MARK: Off-main sort and filter

    /// Called on change, never from `body`. A newer call cancels the older one,
    /// and the work itself runs detached, so typing never waits on 20k albums.
    private func scheduleRebuild(debounce: Bool) {
        rebuildTask?.cancel()
        let albums = store.albums
        let artists = store.artists
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let sort = sort
        rebuildTask = Task {
            if debounce { try? await Task.sleep(for: .milliseconds(180)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Self.compute(albums: albums, artists: artists, query: query, sort: sort)
            }.value
            guard !Task.isCancelled else { return }
            shown = result
            computed = true
        }
    }

    private nonisolated static func compute(albums: [DatabaseManager.AlbumResult],
                                            artists: [DatabaseManager.ArtistResult],
                                            query: String, sort: Sort) -> Shown {
        var albums = albums
        if !query.isEmpty {
            albums = albums.filter {
                $0.album.localizedCaseInsensitiveContains(query)
                    || ($0.artist?.localizedCaseInsensitiveContains(query) ?? false)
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
        let shownArtists = query.isEmpty
            ? artists
            : artists.filter { $0.name.localizedCaseInsensitiveContains(query) }
        var firstID: [String: String] = [:]
        for artist in shownArtists {
            let letter = letter(for: artist.name)
            if firstID[letter] == nil { firstID[letter] = artist.id }
        }
        let letters = firstID.keys.sorted {
            if $0 == "#" { return false }
            if $1 == "#" { return true }
            return $0 < $1
        }
        return Shown(albums: albums, artists: shownArtists, letters: letters, firstArtistID: firstID)
    }

    private nonisolated static func letter(for name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespaces).first else { return "#" }
        let folded = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .uppercased()
        guard let c = folded.first, c.isASCII, c.isLetter else { return "#" }
        return String(c)
    }

    // MARK: Recently played

    /// `recentListens` is one cheap local query; the match to library albums
    /// runs detached because it indexes every album.
    private func loadRecent() async {
        guard store.hasLoaded, !store.albums.isEmpty else { recent = []; return }
        let listens = await client.recentListens(limit: 80)
        let albums = store.albums
        let matched = await Task.detached(priority: .utility) {
            Self.match(listens: listens, in: albums)
        }.value
        guard !Task.isCancelled else { return }
        recent = matched
    }

    private nonisolated static func match(listens: [DatabaseManager.ListenEntry],
                                          in albums: [DatabaseManager.AlbumResult])
        -> [DatabaseManager.AlbumResult] {
        var byPair: [String: DatabaseManager.AlbumResult] = [:]
        var byName: [String: DatabaseManager.AlbumResult] = [:]
        for a in albums {
            let name = a.album.lowercased()
            let pair = name + "|" + (a.artist ?? "").lowercased()
            if byPair[pair] == nil { byPair[pair] = a }
            if byName[name] == nil { byName[name] = a }
        }
        var seen = Set<String>()
        var out: [DatabaseManager.AlbumResult] = []
        for l in listens {
            guard let name = l.album?.lowercased(), !name.isEmpty else { continue }
            let hit = byPair[name + "|" + (l.artist ?? "").lowercased()] ?? byName[name]
            if let hit, seen.insert(hit.albumKey).inserted { out.append(hit) }
            if out.count == 12 { break }
        }
        return out
    }
}

/// Grey tiles in the shape of the grid, so the page keeps its layout while the
/// library loads.
private struct SimpleAlbumSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Spacing.md)], spacing: Spacing.lg) {
                ForEach(0..<12, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 4) {
                        RoundedRectangle(cornerRadius: Radius.md)
                            .aspectRatio(1, contentMode: .fit)
                        RoundedRectangle(cornerRadius: Radius.sm).frame(height: 12)
                        RoundedRectangle(cornerRadius: Radius.sm).frame(width: 70, height: 10)
                    }
                }
            }
            .foregroundStyle(.quaternary)
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
        }
        .scrollDisabled(true)
        .opacity(pulse ? 0.5 : 1)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LS("simple.loading"))
    }
}

private struct SimpleAlbumCell: View {
    let album: DatabaseManager.AlbumResult
    let zoom: Namespace.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AlbumArtView(imageKey: album.imageKey, fillingWidth: 170, cornerRadius: Radius.md)
                .simpleZoomSource(id: album.albumKey, in: zoom)
            Text(album.album.isEmpty ? LS("simple.unknownAlbum") : album.album)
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
    @State private var isSearching = false
    @State private var notice: String?
    @State private var recents: [String] = []
    @AppStorage("simple.recentSearches") private var recentJSON = "[]"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let maxRecents = 8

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
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { OutputSelector() }
            ToolbarItem(placement: .topBarTrailing) {
                if isSearching {
                    ProgressView().accessibilityLabel(LS("multitag.searching"))
                }
            }
        }
        .onAppear { recents = Self.decode(recentJSON) }
    }

    private static func decode(_ json: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    private func store(_ list: [String]) {
        recents = list
        if let data = try? JSONEncoder().encode(list), let text = String(data: data, encoding: .utf8) {
            recentJSON = text
        }
    }

    /// Newest first, no duplicates (ignoring case), at most eight.
    private func remember(_ term: String) {
        let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var list = recents.filter { $0.caseInsensitiveCompare(t) != .orderedSame }
        list.insert(t, at: 0)
        store(Array(list.prefix(Self.maxRecents)))
    }

    private var recentSection: some View {
        Section {
            ForEach(recents, id: \.self) { term in
                Button {
                    Haptics.tap()
                    query = term
                } label: {
                    HStack(spacing: Spacing.md) {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                        Text(term).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.left")
                            .font(.footnote).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            HStack {
                Text(LS("simple.recentSearches"))
                Spacer()
                Button(LS("library.clear")) { store([]) }
                    .font(.subheadline)
                    .frame(minHeight: 44)
            }
            .textCase(nil)
        }
    }

    /// False and a short message when there is nowhere to play, so a tap never
    /// looks like it worked.
    private func requireOutput() -> Bool {
        guard client.hasActiveOutput else { notice = LS("simple.noOutput"); return false }
        return true
    }

    private var librarySearchList: some View {
        List {
            if query.isEmpty && !recents.isEmpty { recentSection }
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
        .onSubmit(of: .search) { remember(query) }
        .safeAreaInset(edge: .bottom) {
            if let notice {
                Text(notice)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.lg).padding(.vertical, Spacing.sm)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, Spacing.sm)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Motion.standard, value: notice)
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { notice = nil }
        }
        .overlay {
            if let results, results.isEmpty, !query.isEmpty, !isSearching {
                ContentUnavailableView.search(text: query)
            } else if query.isEmpty && recents.isEmpty {
                ContentUnavailableView(LS("simple.searchEmptyTitle"),
                                       systemImage: "magnifyingglass",
                                       description: Text(LS("simple.searchEmptyBody")))
            }
        }
        // Debounce: `.task(id:)` cancels the previous run on every keystroke.
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else {
                results = nil; isSearching = false; return
            }
            isSearching = true
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            // The previous results stay on screen until these arrive.
            let found = await client.searchEverything(query: q)
            guard !Task.isCancelled else { return }
            results = found
            isSearching = false
            // A term that stays put and finds something is worth remembering.
            guard !found.isEmpty else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { remember(q) }
        }
    }

    private func trackRow(_ track: TrackRecord) -> some View {
        Button {
            guard requireOutput() else { return }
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
                guard requireOutput() else { return }
                Task { await client.queueToActiveOutput([track], next: true) }
            } label: { Label(LS("simple.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button {
                guard requireOutput() else { return }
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

    var body: some View {
        List {
            Section(LS("simple.moreListen")) {
                row(.playlists, LS("simple.moreDesc.playlists"))
                row(.stationsHub, LS("simple.moreDesc.stations"))
                row(.bookmarks, LS("simple.moreDesc.bookmarks"))
            }
            Section(LS("simple.moreDiscover")) {
                row(.discovery, LS("simple.moreDesc.discovery"))
                row(.sonicSearch, LS("simple.moreDesc.sonicSearch"))
                row(.tasteHub, LS("simple.moreDesc.tasteHub"))
                NavigationLink {
                    UnifiedTasteInsightsView(openSettings: { showSettings = true })
                } label: {
                    MoreRowLabel(icon: "chart.bar.xaxis", tint: .roonInfo,
                                 title: LS("unified.tasteInsightsTitle"),
                                 detail: LS("simple.moreDesc.tasteInsights"))
                }
                row(.lab, LS("simple.moreDesc.lab"))
            }
            Section {
                Button { showSettings = true } label: {
                    MoreRowLabel(icon: "gearshape", tint: .secondary,
                                 title: LS("nav.settings"),
                                 detail: LS("simple.moreDesc.settings"), chevron: true)
                }
                .buttonStyle(.plain)
                Toggle(isOn: $simpleUI) {
                    MoreRowLabel(icon: "iphone", tint: .secondary,
                                 title: LS("settings.simpleUI"),
                                 detail: LS("settings.simpleUIFooter"))
                }
            }
        }
        .navigationTitle(LS("simple.more"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ item: SidebarItem, _ detail: String) -> some View {
        Button { open(item) } label: {
            MoreRowLabel(icon: item.icon, tint: .roonGold, title: item.title,
                         detail: detail, chevron: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("more.\(item)")
    }
}

/// Icon in a tinted rounded square, a name, and one plain line about it.
private struct MoreRowLabel: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    var chevron = false

    var body: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: Radius.xl * 0.75))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .padding(.vertical, Spacing.xs)
        .contentShape(Rectangle())
    }
}

#endif
