import SwiftUI

/// A screen inside the Music library tab.
enum LibraryRoute: Hashable {
    case artists
    case albums(LibraryArtist?)
    case genres
    case genre(LibraryGenre)
    case album(LibraryAlbum)
    /// A directory of the music folder; `nil` is the music folder itself.
    case folder(LibraryFolder?)
    /// A folder of a UPnP/DLNA server; "0" is its top.
    case mediaServer(MediaServer, objectID: String, title: String)
}

/// Browses the Lyrion Music Server (artists, albums, genres, folders, songs
/// and search) and the UPnP/DLNA servers on the network.
/// Choosing a song plays its album or folder from that song.
struct LibraryView: View {
    @ObservedObject var vm: DeviceViewModel
    /// Something started playing.
    let played: () -> Void
    @AppStorage(MusicServerSetting.key) private var serverAddress = ""
    @State private var path: [LibraryRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let client = LyrionClient(address: serverAddress) {
                    LibraryHome(client: client, play: play)
                } else {
                    LibraryStart()
                }
            }
            .navigationDestination(for: LibraryRoute.self) { destination($0) }
            .navigationTitle("Music library")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private func destination(_ route: LibraryRoute) -> some View {
        if case .mediaServer(let server, let objectID, let title) = route {
            MediaServerFolderView(server: server, objectID: objectID, title: title, play: play)
        } else if let client = LyrionClient(address: serverAddress) {
            lyrionDestination(route, client: client)
        }
    }

    @ViewBuilder
    private func lyrionDestination(_ route: LibraryRoute, client: LyrionClient) -> some View {
        switch route {
        case .artists:           ArtistsView(client: client, play: play)
        case .albums(let artist): AlbumsView(client: client, artist: artist, play: play)
        case .genres:            GenresView(client: client, play: play)
        case .genre(let genre):  GenreView(client: client, genre: genre, play: play)
        case .album(let album):  AlbumView(client: client, album: album, play: play)
        case .folder(let folder): FolderView(client: client, folder: folder, play: play)
        case .mediaServer:       EmptyView()
        }
    }

    private func play(_ items: [PlayItem], _ index: Int) {
        vm.play(items, startAt: index)
        played()
    }
}

private typealias PlayAction = ([PlayItem], Int) -> Void

// MARK: - Home

/// Without a Lyrion Music Server: the UPnP/DLNA servers, and setting one up.
private struct LibraryStart: View {
    var body: some View {
        List {
            MediaServersSection()
            Section {
                NavigationLink {
                    MusicServerSetupView(onDone: {})
                        .navigationTitle("Music server")
                } label: {
                    Text("Set up Lyrion Music Server").foregroundColor(.white)
                }
            } footer: {
                Text("Lyrion Music Server (formerly Logitech Media Server) adds artists, albums, genres and search.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
    }
}

private struct LibraryHome: View {
    let client: LyrionClient
    let play: PlayAction

    @State private var query = ""
    @State private var albums: [LibraryAlbum] = []
    @State private var songs: [PlayItem] = []
    @State private var isSearching = false

    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    NavigationLink(value: LibraryRoute.artists) {
                        Label("Artists", systemImage: "music.mic")
                    }
                    NavigationLink(value: LibraryRoute.albums(nil)) {
                        Label("Albums", systemImage: "square.stack")
                    }
                    NavigationLink(value: LibraryRoute.genres) {
                        Label("Genres", systemImage: "guitars")
                    }
                    NavigationLink(value: LibraryRoute.folder(nil)) {
                        Label("Folders", systemImage: "folder")
                    }
                } header: {
                    Text(verbatim: "Lyrion Music Server")
                }
                MediaServersSection()
            } else if isSearching {
                HStack(spacing: 10) {
                    ProgressView().accessibilityHidden(true)
                    Text("Searching…")
                }
            } else {
                if !albums.isEmpty {
                    Section("Albums") {
                        ForEach(albums) { album in
                            NavigationLink(value: LibraryRoute.album(album)) {
                                AlbumRow(album: album)
                            }
                        }
                    }
                }
                if !songs.isEmpty {
                    Section("Songs") {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                            SongRow(song: song, number: nil) { play(songs, i) }
                        }
                    }
                }
                if albums.isEmpty && songs.isEmpty {
                    Text("Nothing found.").foregroundColor(.gray)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text("Artist, album or song"))
        .task(id: query) {
            let text = query.trimmingCharacters(in: .whitespaces)
            // Also ends a search that a shorter query cancelled, or it would keep "Searching…".
            guard text.count >= 2 else { albums = []; songs = []; isSearching = false; return }
            try? await Task.sleep(for: .milliseconds(400))   // wait until typing pauses
            guard !Task.isCancelled else { return }
            isSearching = true
            async let a = try? client.albums(search: text)
            async let s = try? client.searchTracks(text)
            let (foundAlbums, foundSongs) = await (a ?? [], s ?? [])
            guard !Task.isCancelled else { return }
            albums = foundAlbums
            songs = foundSongs
            isSearching = false
            AccessibilityNotification.Announcement(
                String(localized: "\(foundAlbums.count) albums and \(foundSongs.count) songs found")).post()
        }
    }
}

// MARK: - Lists

private struct ArtistsView: View {
    let client: LyrionClient
    let play: PlayAction
    @State private var artists: [LibraryArtist]?
    @State private var error: String?

    var body: some View {
        LoadingList(items: artists, error: error) { artist in
            NavigationLink(value: LibraryRoute.albums(artist)) {
                Text(verbatim: artist.name)
            }
        }
        .navigationTitle("Artists")
        .task {
            do { artists = try await client.artists() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct AlbumsView: View {
    let client: LyrionClient
    let artist: LibraryArtist?
    let play: PlayAction
    @State private var albums: [LibraryAlbum]?
    @State private var error: String?

    var body: some View {
        LoadingList(items: albums, error: error) { album in
            NavigationLink(value: LibraryRoute.album(album)) {
                AlbumRow(album: album)
            }
        }
        .navigationTitle(artist.map { Text(verbatim: $0.name) } ?? Text("Albums"))
        .task {
            do { albums = try await client.albums(artistID: artist?.id) } catch { self.error = error.localizedDescription }
        }
    }
}

private struct GenresView: View {
    let client: LyrionClient
    let play: PlayAction
    @State private var genres: [LibraryGenre]?
    @State private var error: String?

    var body: some View {
        LoadingList(items: genres, error: error) { genre in
            NavigationLink(value: LibraryRoute.genre(genre)) {
                Text(verbatim: genre.name)
            }
        }
        .navigationTitle("Genres")
        .task {
            do { genres = try await client.genres() } catch { self.error = error.localizedDescription }
        }
    }
}

/// The albums of one genre, and all its songs in random order.
private struct GenreView: View {
    let client: LyrionClient
    let genre: LibraryGenre
    let play: PlayAction
    @State private var albums: [LibraryAlbum]?
    @State private var error: String?
    @State private var isLoadingSongs = false

    var body: some View {
        List {
            if let albums {
                Section {
                    Button(action: shuffle) {
                        HStack(spacing: 12) {
                            if isLoadingSongs {
                                ProgressView().accessibilityHidden(true)
                            } else {
                                Image(systemName: "shuffle").accessibilityHidden(true)
                            }
                            Text("Shuffle play").fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundColor(.orange)
                    }
                    .disabled(albums.isEmpty || isLoadingSongs)
                    .accessibilityHint("Plays songs of this genre in random order")
                }
                Section("Albums") {
                    if albums.isEmpty { Text("Nothing found.").foregroundColor(.gray) }
                    ForEach(albums) { album in
                        NavigationLink(value: LibraryRoute.album(album)) {
                            AlbumRow(album: album)
                        }
                    }
                }
            } else if let error {
                Text(error).foregroundColor(.gray)
            } else {
                ProgressView().frame(maxWidth: .infinity).accessibilityLabel("Loading")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(Text(verbatim: genre.name))
        .task {
            do { albums = try await client.albums(genre: genre) } catch { self.error = error.localizedDescription }
        }
    }

    private func shuffle() {
        isLoadingSongs = true
        Task {
            defer { isLoadingSongs = false }
            do {
                let songs = try await client.shuffledTracks(genre: genre)
                if !songs.isEmpty { play(songs, 0) }
            } catch {
                AccessibilityNotification.Announcement(error.localizedDescription).post()
            }
        }
    }
}

private struct AlbumView: View {
    let client: LyrionClient
    let album: LibraryAlbum
    let play: PlayAction
    @State private var songs: [PlayItem]?
    @State private var error: String?

    var body: some View {
        List {
            if let songs {
                Section {
                    Button {
                        play(songs, 0)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.fill").accessibilityHidden(true)
                            Text("Play album").fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundColor(.orange)
                    }
                    .disabled(songs.isEmpty)
                }
                Section {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                        SongRow(song: song, number: i + 1, showArtist: song.artist != album.artist) { play(songs, i) }
                    }
                } header: {
                    Text(verbatim: [album.artist, album.year > 0 ? "\(album.year)" : ""]
                        .filter { !$0.isEmpty }.joined(separator: ", "))
                }
            } else if let error {
                Text(error).foregroundColor(.gray)
            } else {
                ProgressView().frame(maxWidth: .infinity).accessibilityLabel("Loading")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(Text(verbatim: album.title))
        .task {
            do { songs = try await client.tracks(albumID: album.id) } catch { self.error = error.localizedDescription }
        }
    }
}

/// A directory: its subfolders, then its songs, as the files are named.
private struct FolderView: View {
    let client: LyrionClient
    let folder: LibraryFolder?
    let play: PlayAction
    @State private var content: (folders: [LibraryFolder], songs: [PlayItem])?
    @State private var error: String?

    var body: some View {
        List {
            if let content {
                if !content.songs.isEmpty {
                    Section {
                        Button {
                            play(content.songs, 0)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "play.fill").accessibilityHidden(true)
                                Text("Play all").fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundColor(.orange)
                        }
                    }
                }
                if !content.folders.isEmpty {
                    Section {
                        ForEach(content.folders) { sub in
                            NavigationLink(value: LibraryRoute.folder(sub)) {
                                Label {
                                    Text(verbatim: sub.name).foregroundColor(.white)
                                } icon: {
                                    Image(systemName: "folder").foregroundColor(.orange)
                                }
                            }
                        }
                    }
                }
                if !content.songs.isEmpty {
                    Section {
                        ForEach(Array(content.songs.enumerated()), id: \.element.id) { i, song in
                            SongRow(song: song, number: nil) { play(content.songs, i) }
                        }
                    }
                }
                if content.folders.isEmpty && content.songs.isEmpty {
                    Text("Nothing found.").foregroundColor(.gray)
                }
            } else if let error {
                Text(error).foregroundColor(.gray)
            } else {
                ProgressView().frame(maxWidth: .infinity).accessibilityLabel("Loading")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(folder.map { Text(verbatim: $0.name) } ?? Text("Folders"))
        .task {
            do { content = try await client.folder(id: folder?.id) } catch { self.error = error.localizedDescription }
        }
    }
}

/// A list that shows a spinner while loading and the error if loading failed.
private struct LoadingList<Item: Identifiable, Row: View>: View {
    let items: [Item]?
    let error: String?
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        List {
            if let items {
                if items.isEmpty { Text("Nothing found.").foregroundColor(.gray) }
                ForEach(items) { row($0) }
            } else if let error {
                Text(error).foregroundColor(.gray)
            } else {
                ProgressView().frame(maxWidth: .infinity).accessibilityLabel("Loading")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
    }
}

// MARK: - Rows

private struct AlbumRow: View {
    let album: LibraryAlbum

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: album.title).foregroundColor(.white)
            if !album.artist.isEmpty {
                Text(verbatim: album.artist).font(.caption).foregroundColor(Color(white: 0.65))
            }
        }
    }
}

struct SongRow: View {
    let song: PlayItem
    let number: Int?
    var showArtist = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let number {
                    Text(verbatim: "\(number)")
                        .font(.callout.monospacedDigit())
                        .foregroundColor(Color(white: 0.6))
                        .frame(minWidth: 24, alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: song.title).foregroundColor(.white)
                    if showArtist && !song.artist.isEmpty {
                        Text(verbatim: song.artist).font(.caption).foregroundColor(Color(white: 0.65))
                    }
                }
                Spacer(minLength: 0)
                if song.duration > 0 {
                    Text(Duration.seconds(song.duration).formatted(.time(pattern: .minuteSecond)))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(Color(white: 0.6))
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [number.map { "\($0)." } ?? "", song.title,
                                            showArtist ? song.artist : ""]
            .filter { !$0.isEmpty }.joined(separator: " ")))
        .accessibilityValue(song.duration > 0
            ? Text(Duration.seconds(song.duration).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
            : Text(verbatim: ""))
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Server setup

/// Shown when no music server is set: search the network or type the address.
struct MusicServerSetupView: View {
    let onDone: () -> Void
    @AppStorage(MusicServerSetting.key) private var serverAddress = ""
    @State private var typed = ""
    @State private var isSearching = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Button {
                    search()
                } label: {
                    HStack(spacing: 10) {
                        if isSearching { ProgressView().accessibilityHidden(true) }
                        Text(isSearching ? "Searching the network…" : "Search for music server")
                    }
                }
                .disabled(isSearching)
            } footer: {
                Text("Looks for a Lyrion Music Server (formerly Logitech Media Server) on your network.")
            }
            Section("Or enter the address") {
                TextField("Server address", text: $typed, prompt: Text(verbatim: "192.168.1.10:9000"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(check)
                Button("Use this address", action: check)
            }
            if let message {
                Section { Text(message).foregroundColor(.gray) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
    }

    private func search() {
        isSearching = true
        message = nil
        Task {
            let found = await NetworkScanner.findMusicServers()
            isSearching = false
            if let first = found.first {
                use(first)
            } else {
                message = String(localized: "No music server found on this network.")
                AccessibilityNotification.Announcement(message!).post()
            }
        }
    }

    private func check() {
        guard !isSearching, let client = LyrionClient(address: typed) else { return }
        isSearching = true
        message = nil
        Task {
            let ok = (try? await client.serverStatus()) != nil
            isSearching = false
            if ok {
                use("\(client.host):\(client.port)")
            } else {
                message = String(localized: "No music server answers at this address.")
                AccessibilityNotification.Announcement(message!).post()
            }
        }
    }

    private func use(_ address: String) {
        serverAddress = address
        AccessibilityNotification.Announcement(String(localized: "Music server found: \(address)")).post()
        onDone()
    }
}
