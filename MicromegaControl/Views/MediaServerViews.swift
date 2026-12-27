import SwiftUI

/// The UPnP/DLNA servers on the network, in the Music library tab.
struct MediaServersSection: View {
    @ObservedObject private var directory = MediaServerDirectory.shared

    var body: some View {
        Section {
            ForEach(directory.servers) { server in
                NavigationLink(value: LibraryRoute.mediaServer(server, objectID: "0", title: server.name)) {
                    Label {
                        Text(verbatim: server.name).foregroundColor(.white)
                    } icon: {
                        Image(systemName: "server.rack").foregroundColor(.orange)
                    }
                }
                .swipeActions {
                    Button("Remove", role: .destructive) { directory.remove(server) }
                }
            }
            if directory.isSearching {
                HStack(spacing: 10) {
                    ProgressView().accessibilityHidden(true)
                    Text("Searching the network…").foregroundColor(Color(white: 0.7))
                }
                .accessibilityElement(children: .combine)
            } else {
                if directory.servers.isEmpty {
                    Text("No media server found.").foregroundColor(Color(white: 0.7))
                }
                Button("Search again") { directory.search(again: true) }
                    .tint(.orange)
            }
            NavigationLink {
                AddMediaServerView()
            } label: {
                Text("Add server by address").foregroundColor(.white)
            }
        } header: {
            Text("UPnP/DLNA servers")
        } footer: {
            Text("Media servers on your network, e.g. Twonky, MiniDLNA, Plex, a NAS or a FRITZ!Box. A song plays its folder from there.")
        }
        .onAppear { directory.search() }
    }
}

/// A folder of a media server: its subfolders, then its songs.
struct MediaServerFolderView: View {
    let server: MediaServer
    let objectID: String
    let title: String
    let play: ([PlayItem], Int) -> Void

    @State private var objects: [MediaObject]?
    @State private var total = 0
    @State private var error: String?
    @State private var loadingMore = false

    private static let pageSize = 500

    private var folders: [MediaObject] {
        (objects ?? []).filter { $0.isContainer && !(objectID == "0" && ContentDirectory.hidesAtTop($0)) }
    }

    /// The songs, with their track numbers when the folder is one album.
    private var songs: [(item: PlayItem, number: Int?)] {
        let audio = (objects ?? []).filter(\.isAudio)
        let isAlbum = !audio.isEmpty && audio.allSatisfy { $0.trackNumber != nil }
            && Set(audio.map(\.album)).count == 1
        return audio.compactMap { object in
            object.playItem(server: server).map { ($0, isAlbum ? object.trackNumber : nil) }
        }
    }

    var body: some View {
        List {
            if let objects {
                let songs = self.songs
                let items = songs.map(\.item)
                if !songs.isEmpty {
                    Section {
                        Button {
                            play(items, 0)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "play.fill").accessibilityHidden(true)
                                Text("Play all").fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundColor(.orange)
                        }
                    }
                }
                if !folders.isEmpty {
                    Section {
                        ForEach(folders) { folder in
                            NavigationLink(value: LibraryRoute.mediaServer(server, objectID: folder.id, title: folder.title)) {
                                folderRow(folder)
                            }
                        }
                    }
                }
                if !songs.isEmpty {
                    Section {
                        ForEach(Array(songs.enumerated()), id: \.element.item.id) { i, song in
                            SongRow(song: song.item, number: song.number) { play(items, i) }
                        }
                    }
                }
                if objects.count < total {
                    Button {
                        Task { await loadMore() }
                    } label: {
                        HStack(spacing: 10) {
                            if loadingMore { ProgressView().accessibilityHidden(true) }
                            Text("Show more (\(objects.count) of \(total))")
                        }
                    }
                    .disabled(loadingMore)
                    .tint(.orange)
                } else if folders.isEmpty && songs.isEmpty {
                    Text("No music in this folder.").foregroundColor(.gray)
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
        .navigationTitle(Text(verbatim: title))
        .task {
            guard objects == nil else { return }
            do {
                let page = try await ContentDirectory(server: server).browse(objectID, count: Self.pageSize)
                objects = page.objects
                total = page.total
            } catch {
                self.error = String(localized: "The media server does not answer: \(error.localizedDescription)")
            }
        }
    }

    private func folderRow(_ folder: MediaObject) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: folder.title).foregroundColor(.white)
                if folder.isAlbum && !folder.artist.isEmpty {
                    Text(verbatim: folder.artist).font(.caption).foregroundColor(Color(white: 0.65))
                }
            }
        } icon: {
            Image(systemName: folder.isAlbum ? "square.stack" : "folder").foregroundColor(.orange)
        }
    }

    private func loadMore() async {
        guard let loaded = objects, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await ContentDirectory(server: server).browse(objectID, start: loaded.count, count: Self.pageSize)
            let known = Set(loaded.map(\.id))
            objects = loaded + page.objects.filter { !known.contains($0.id) }
            // A server that returns nothing more: stop offering more.
            total = page.objects.isEmpty ? loaded.count : page.total
        } catch {
            AccessibilityNotification.Announcement(error.localizedDescription).post()
        }
    }
}

/// Adds a media server the search does not find, by its address.
struct AddMediaServerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var isChecking = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                TextField("Server address", text: $typed, prompt: Text(verbatim: "192.168.1.20"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(check)
                Button(action: check) {
                    HStack(spacing: 10) {
                        if isChecking { ProgressView().accessibilityHidden(true) }
                        Text("Add server")
                    }
                }
                .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty || isChecking)
            } footer: {
                Text("The server's address, with its port if you know it (192.168.1.20:8200), or the address of its description.")
            }
            if let message {
                Section { Text(message).foregroundColor(.orange) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Add server")
    }

    private func check() {
        guard !isChecking else { return }
        isChecking = true
        message = nil
        Task {
            defer { isChecking = false }
            if let server = await MediaServerDirectory.shared.add(address: typed) {
                AccessibilityNotification.Announcement(String(localized: "\(server.name) added")).post()
                dismiss()
            } else {
                let text = String(localized: "No media server answers at this address.")
                message = text
                AccessibilityNotification.Announcement(text).post()
            }
        }
    }
}
