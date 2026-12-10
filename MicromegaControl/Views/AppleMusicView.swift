import AVKit
import MusicKit
import SwiftUI

/// Apple Music: your library, recently played and catalog search. The phone
/// plays, and the M-One is chosen as AirPlay output.
struct AppleMusicView: View {
    @ObservedObject var vm: DeviceViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var status = MusicAuthorization.currentStatus

    var body: some View {
        NavigationStack {
            Group {
                switch status {
                case .authorized:
                    AppleMusicHome(play: play)
                case .notDetermined:
                    accessView
                default:
                    deniedView
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(Text(verbatim: "Apple Music"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(.white)
                }
            }
        }
    }

    private var accessView: some View {
        notice("Play Apple Music on the amplifier over AirPlay.",
               button: "Allow access to Apple Music") {
            Task { status = await MusicAuthorization.request() }
        }
    }

    private var deniedView: some View {
        notice("Micromega Control has no access to Apple Music. You can allow it in Settings.",
               button: "Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
    }

    /// One button, explained in the footer below it.
    private func notice(_ text: LocalizedStringKey, button: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        List {
            Section {
                Button(action: action) { Text(button) }
                    .tint(.orange)
            } footer: {
                Text(text)
            }
        }
    }

    /// Runs a play action; once Apple Music plays, the main screen follows it.
    private func play(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                await vm.startedAppleMusic()
                dismiss()
            } catch {
                vm.errorMessage = String(localized: "Apple Music cannot play this: \(error.localizedDescription)")
            }
        }
    }
}

private typealias PlayAction = (@escaping () async throws -> Void) -> Void

// MARK: - Home

private struct AppleMusicHome: View {
    let play: PlayAction

    @State private var query = ""
    @State private var results: MusicCatalogSearchResponse?
    @State private var libraryResults: MusicLibrarySearchResponse?
    @State private var isSearching = false
    @State private var recent: MusicItemCollection<RecentlyPlayedMusicItem> = []

    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    AirPlayRow()
                } header: {
                    Text("Output")
                } footer: {
                    Text("Choose your amplifier with AirPlay. iOS usually remembers it for the next time.")
                }
                Section("Library") {
                    NavigationLink { LibraryList<Playlist>(title: "Playlists", play: play) } label: {
                        Label("Playlists", systemImage: "music.note.list")
                    }
                    NavigationLink { LibraryList<Album>(title: "Albums", play: play) } label: {
                        Label("Albums", systemImage: "square.stack")
                    }
                    NavigationLink { LibraryList<Artist>(title: "Artists", play: play) } label: {
                        Label("Artists", systemImage: "music.mic")
                    }
                }
                if !recent.isEmpty {
                    Section("Recently played") {
                        ForEach(recent) { item in
                            Button { play { try await AppleMusic.play(item) } } label: {
                                MusicRow(title: item.title, subtitle: item.subtitle ?? "", artwork: item.artwork)
                            }
                            .accessibilityHint("Plays on the amplifier")
                        }
                    }
                }
            } else if isSearching {
                HStack(spacing: 10) {
                    ProgressView().accessibilityHidden(true)
                    Text("Searching…")
                }
            } else {
                searchResults
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text("Artist, album, song or playlist"))
        .task {
            recent = (try? await MusicRecentlyPlayedContainerRequest().response().items) ?? []
        }
        .task(id: query) { await search() }
    }

    @ViewBuilder
    private var searchResults: some View {
        let songs = Array(results?.songs ?? [])
        let albums = Array(results?.albums ?? [])
        let playlists = Array(results?.playlists ?? [])
        let artists = Array(results?.artists ?? [])
        let librarySongs = Array(libraryResults?.songs ?? [])
        let libraryAlbums = Array(libraryResults?.albums ?? [])
        if !librarySongs.isEmpty || !libraryAlbums.isEmpty {
            Section("In my library") {
                ForEach(libraryAlbums) { album in
                    NavigationLink { AlbumDetail(album: album, play: play) } label: {
                        MusicRow(title: album.title, subtitle: album.artistName, artwork: album.artwork)
                    }
                }
                ForEach(librarySongs) { song in
                    songButton(song, in: librarySongs)
                }
            }
        }
        if !songs.isEmpty {
            Section("Songs") {
                ForEach(songs) { song in songButton(song, in: songs) }
            }
        }
        if !albums.isEmpty {
            Section("Albums") {
                ForEach(albums) { album in
                    NavigationLink { AlbumDetail(album: album, play: play) } label: {
                        MusicRow(title: album.title, subtitle: album.artistName, artwork: album.artwork)
                    }
                }
            }
        }
        if !playlists.isEmpty {
            Section("Playlists") {
                ForEach(playlists) { playlist in
                    NavigationLink { PlaylistDetail(playlist: playlist, play: play) } label: {
                        MusicRow(title: playlist.name, subtitle: playlist.curatorName ?? "", artwork: playlist.artwork)
                    }
                }
            }
        }
        if !artists.isEmpty {
            Section("Artists") {
                ForEach(artists) { artist in
                    NavigationLink { ArtistDetail(artist: artist, play: play) } label: {
                        MusicRow(title: artist.name, subtitle: "", artwork: artist.artwork)
                    }
                }
            }
        }
        if songs.isEmpty && albums.isEmpty && playlists.isEmpty && artists.isEmpty
            && librarySongs.isEmpty && libraryAlbums.isEmpty {
            Text("Nothing found.").foregroundColor(.gray)
        }
    }

    private func songButton(_ song: Song, in list: [Song]) -> some View {
        Button { play { try await AppleMusic.play(list, startingAt: song) } } label: {
            MusicRow(title: song.title, subtitle: [song.artistName, song.albumTitle ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " · "), artwork: song.artwork)
        }
        .accessibilityHint("Plays on the amplifier")
    }

    /// Searches the catalog (needs a subscription) and your own library.
    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { results = nil; libraryResults = nil; return }
        try? await Task.sleep(for: .milliseconds(400))   // wait until typing pauses
        guard !Task.isCancelled else { return }
        isSearching = true
        var catalog = MusicCatalogSearchRequest(term: text, types: [Song.self, Album.self, Playlist.self, Artist.self])
        catalog.limit = 15
        var library = MusicLibrarySearchRequest(term: text, types: [Song.self, Album.self])
        library.limit = 10
        async let c = try? catalog.response()
        async let l = try? library.response()
        let (foundCatalog, foundLibrary) = await (c, l)
        guard !Task.isCancelled else { return }
        results = foundCatalog
        libraryResults = foundLibrary
        isSearching = false
        let count = (foundCatalog?.songs.count ?? 0) + (foundCatalog?.albums.count ?? 0)
            + (foundCatalog?.playlists.count ?? 0) + (foundCatalog?.artists.count ?? 0)
            + (foundLibrary?.songs.count ?? 0) + (foundLibrary?.albums.count ?? 0)
        AccessibilityNotification.Announcement(count == 0
            ? String(localized: "Nothing found.")
            : String(localized: "\(count) results found")).post()
    }
}

// MARK: - Library lists

private protocol LibraryListItem: MusicLibraryRequestable, MusicItem, Identifiable {
    var rowTitle: String { get }
    var rowSubtitle: String { get }
    var rowArtwork: Artwork? { get }
}

extension Playlist: LibraryListItem {
    var rowTitle: String { name }
    var rowSubtitle: String { curatorName ?? "" }
    var rowArtwork: Artwork? { artwork }
}

extension Album: LibraryListItem {
    var rowTitle: String { title }
    var rowSubtitle: String { artistName }
    var rowArtwork: Artwork? { artwork }
}

extension Artist: LibraryListItem {
    var rowTitle: String { name }
    var rowSubtitle: String { "" }
    var rowArtwork: Artwork? { artwork }
}

private struct LibraryList<Item: LibraryListItem>: View {
    let title: LocalizedStringKey
    let play: PlayAction
    @State private var items: [Item]?
    @State private var failed = false

    var body: some View {
        List {
            if let items {
                if items.isEmpty {
                    Text("Nothing here yet.").foregroundColor(.gray)
                }
                ForEach(items) { item in
                    NavigationLink { destination(item) } label: {
                        MusicRow(title: item.rowTitle, subtitle: item.rowSubtitle, artwork: item.rowArtwork)
                    }
                }
            } else if failed {
                Text("Apple Music does not answer. Please try again later.").foregroundColor(.gray)
            } else {
                HStack(spacing: 10) {
                    ProgressView().accessibilityHidden(true)
                    Text("Loading…")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title)
        .task {
            guard items == nil else { return }
            do {
                let found = Array(try await MusicLibraryRequest<Item>().response().items)
                items = found.sorted { $0.rowTitle.localizedStandardCompare($1.rowTitle) == .orderedAscending }
            } catch {
                failed = true
            }
        }
    }

    @ViewBuilder
    private func destination(_ item: Item) -> some View {
        if let album = item as? Album {
            AlbumDetail(album: album, play: play)
        } else if let playlist = item as? Playlist {
            PlaylistDetail(playlist: playlist, play: play)
        } else if let artist = item as? Artist {
            ArtistDetail(artist: artist, play: play)
        }
    }
}

// MARK: - Details

private struct AlbumDetail: View {
    let album: Album
    let play: PlayAction
    @State private var tracks: MusicItemCollection<Track>?

    var body: some View {
        TrackList(title: album.title, subtitle: album.artistName, artwork: album.artwork, tracks: tracks,
                  playAll: { play { try await AppleMusic.play(album) } },
                  playTrack: { track in
                      guard let tracks else { return }
                      play { try await AppleMusic.play(tracks, startingAt: track) }
                  })
        .task { tracks = (try? await album.with([.tracks]).tracks) ?? [] }
    }
}

private struct PlaylistDetail: View {
    let playlist: Playlist
    let play: PlayAction
    @State private var tracks: MusicItemCollection<Track>?

    var body: some View {
        TrackList(title: playlist.name, subtitle: playlist.curatorName ?? "", artwork: playlist.artwork, tracks: tracks,
                  playAll: { play { try await AppleMusic.play(playlist) } },
                  playTrack: { track in
                      guard let tracks else { return }
                      play { try await AppleMusic.play(tracks, startingAt: track) }
                  })
        .task { tracks = (try? await playlist.with([.tracks]).tracks) ?? [] }
    }
}

private struct ArtistDetail: View {
    let artist: Artist
    let play: PlayAction
    @State private var albums: [Album]?

    var body: some View {
        List {
            if let albums {
                if albums.isEmpty { Text("Nothing here yet.").foregroundColor(.gray) }
                ForEach(albums) { album in
                    NavigationLink { AlbumDetail(album: album, play: play) } label: {
                        MusicRow(title: album.title, subtitle: album.releaseDate.map { String(Calendar.current.component(.year, from: $0)) } ?? "",
                                 artwork: album.artwork)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView().accessibilityHidden(true)
                    Text("Loading…")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(Text(verbatim: artist.name))
        .task {
            let found = (try? await artist.with([.albums]).albums).map(Array.init) ?? []
            albums = found.sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
        }
    }
}

private struct TrackList: View {
    let title: String
    let subtitle: String
    let artwork: Artwork?
    let tracks: MusicItemCollection<Track>?
    let playAll: () -> Void
    let playTrack: (Track) -> Void

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    if let artwork {
                        ArtworkImage(artwork, width: 80, height: 80).cornerRadius(8).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: title).font(.headline).foregroundColor(.white)
                        if !subtitle.isEmpty {
                            Text(verbatim: subtitle).font(.subheadline).foregroundColor(Color(white: 0.65))
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Button(action: playAll) {
                    Label("Play all", systemImage: "play.fill")
                }
                .tint(.orange)
            }
            Section {
                if let tracks {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                        Button { playTrack(track) } label: {
                            HStack(spacing: 12) {
                                Text(verbatim: "\(i + 1)").font(.body.monospacedDigit()).foregroundColor(.gray)
                                    .frame(minWidth: 24, alignment: .trailing)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: track.title).foregroundColor(.white)
                                    if track.artistName != subtitle {
                                        Text(verbatim: track.artistName).font(.caption).foregroundColor(Color(white: 0.65))
                                    }
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Plays on the amplifier")
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView().accessibilityHidden(true)
                        Text("Loading…")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(Text(verbatim: title))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Rows

private struct MusicRow: View {
    let title: String
    let subtitle: String
    let artwork: Artwork?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let artwork {
                    ArtworkImage(artwork, width: 44, height: 44)
                } else {
                    Image(systemName: "music.note").foregroundColor(.gray)
                }
            }
            .frame(width: 44, height: 44)
            .cornerRadius(6)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).foregroundColor(.white)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle).font(.caption).foregroundColor(Color(white: 0.65))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Shows the current audio output and Apple's AirPlay button to change it.
private struct AirPlayRow: View {
    @State private var output = AppleMusic.output

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AirPlay output").foregroundColor(.white)
                Text(verbatim: output.name.isEmpty ? String(localized: "This iPhone") : output.name)
                    .font(.caption).foregroundColor(output.isAirPlay ? .green : Color(white: 0.65))
            }
            .accessibilityElement(children: .combine)
            Spacer()
            RoutePicker()
                .frame(width: 44, height: 44)
                .accessibilityLabel("Choose AirPlay output")
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            Task { @MainActor in output = AppleMusic.output }
        }
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = .systemOrange
        view.tintColor = .white
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
