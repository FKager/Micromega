import SwiftUI

/// A screen inside the radio sheet, so "Back" can open it again.
enum RadioRoute: Hashable {
    case archive(ArchiveStation, day: Date)
    case genre(id: String)
    case saved
}

/// Station list: own favorites, past programs, Austrian stations, genres
/// and a directory search.
struct RadioView: View {
    @ObservedObject var vm: DeviceViewModel
    @ObservedObject private var saved = SavedRecordings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var path: [RadioRoute]

    @State private var favorites = UserDefaults.standard.favoriteStations
    @State private var query = ""
    @State private var results: [PlayItem] = []
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?

    /// `path` opens the sheet at a station's archive day or a genre.
    init(vm: DeviceViewModel, path: [RadioRoute] = []) {
        self.vm = vm
        _path = State(initialValue: path)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !query.isEmpty {
                    searchSection
                } else {
                    if !favorites.isEmpty {
                        Section("My stations") {
                            ForEach(favorites) { stationRow($0) }
                                .onDelete { favorites.remove(atOffsets: $0); saveFavorites() }
                        }
                    }
                    Section {
                        ForEach(ArchiveStation.radio) { archiveLink($0) }
                        if !saved.recordings.isEmpty {
                            NavigationLink(value: RadioRoute.saved) {
                                Label {
                                    Text("Saved programs").foregroundColor(.white)
                                } icon: {
                                    Image(systemName: "arrow.down.circle").foregroundColor(.orange)
                                }
                            }
                        }
                    } header: {
                        Text("Listen again")
                    }
                    Section {
                        ForEach(ArchiveStation.tv) { archiveLink($0) }
                    } header: {
                        Text("TV programs to listen to")
                    }
                    Section("Austrian stations") {
                        ForEach(RadioDirectory.austria) { stationRow($0) }
                    }
                    Section("Genres") {
                        ForEach(RadioDirectory.genres) { genre in
                            NavigationLink(value: RadioRoute.genre(id: genre.id)) {
                                Label {
                                    Text(genre.name).foregroundColor(.white)
                                } icon: {
                                    Image(systemName: genre.symbol).foregroundColor(.orange)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationDestination(for: RadioRoute.self) { route in
                switch route {
                case .archive(let station, let day):
                    ArchiveView(station: station, day: day, vm: vm, close: { finish(archiveDay: $0) })
                case .saved:
                    SavedRecordingsView(vm: vm, close: { finish() })
                case .genre(let id):
                    if let genre = RadioDirectory.genres.first(where: { $0.id == id }) {
                        GenreStationsView(genre: genre, vm: vm, favorites: $favorites, close: { finish() })
                    }
                }
            }
            .navigationTitle("Radio")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Search stations"))
            .onSubmit(of: .search) { search() }
            .onChange(of: query) { _, text in
                if text.isEmpty { searchTask?.cancel(); results = []; searchError = nil }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(.white)
                }
            }
        }
    }

    @ViewBuilder
    private var searchSection: some View {
        Section {
            if isSearching {
                HStack(spacing: 10) {
                    ProgressView().accessibilityHidden(true)
                    Text("Searching…")
                }
            } else if let searchError {
                Text(searchError).foregroundColor(.gray)
            } else if results.isEmpty {
                Text("Press Search on the keyboard to find stations.").foregroundColor(.gray)
            } else {
                ForEach(results) { stationRow($0) }
            }
        } header: {
            Text("Search results")
        } footer: {
            Text("From radio-browser.info. Only stations the amplifier can play are shown.")
        }
    }

    private func archiveLink(_ station: ArchiveStation) -> some View {
        NavigationLink(value: RadioRoute.archive(station, day: ORFArchive.availableDays().first!)) {
            Label {
                Text(verbatim: station.name).foregroundColor(.white)
            } icon: {
                Image(systemName: station.isTV ? "tv" : "clock.arrow.circlepath")
                    .symbolRenderingMode(.monochrome)
                    .foregroundColor(.orange)
            }
        }
        .accessibilityHint("Shows the programs of the last 30 days")
    }

    private func stationRow(_ station: PlayItem) -> some View {
        StationRow(station: station, vm: vm, favorites: $favorites, close: { finish() })
    }

    /// Something plays: remember this screen (and the archive's day) for
    /// "Back", then close.
    private func finish(archiveDay: Date? = nil) {
        var origin = path
        if let archiveDay, case .archive(let station, _)? = origin.last {
            origin[origin.count - 1] = .archive(station, day: archiveDay)
        }
        vm.playOrigin = .radio(origin)
        dismiss()
    }

    private func saveFavorites() { UserDefaults.standard.favoriteStations = favorites }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        searchTask?.cancel()
        isSearching = true
        searchError = nil
        searchTask = Task {
            do {
                let found = try await RadioDirectory.search(text)
                guard !Task.isCancelled else { return }
                results = found
                if found.isEmpty { searchError = String(localized: "No stations found.") }
                AccessibilityNotification.Announcement(found.isEmpty
                    ? String(localized: "No stations found.")
                    : String(localized: "\(found.count) stations found")).post()
            } catch {
                guard !Task.isCancelled else { return }
                searchError = String(localized: "The station directory does not answer. Please try again later.")
                AccessibilityNotification.Announcement(searchError!).post()
            }
            isSearching = false
        }
    }
}

/// The stations of one genre: the chosen ones, then the directory's.
struct GenreStationsView: View {
    let genre: RadioDirectory.Genre
    @ObservedObject var vm: DeviceViewModel
    @Binding var favorites: [PlayItem]
    let close: () -> Void

    @State private var found: [PlayItem] = []
    @State private var isLoading = true
    @State private var failure: String?

    var body: some View {
        List {
            if !genre.stations.isEmpty {
                Section("Recommended") {
                    ForEach(genre.stations) { row($0) }
                }
            }
            Section {
                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView().accessibilityHidden(true)
                        Text("Loading…")
                    }
                } else if let failure {
                    Text(failure).foregroundColor(.gray)
                } else {
                    ForEach(found) { row($0) }
                }
            } header: {
                Text("Most listened")
            } footer: {
                Text("From radio-browser.info. Only stations the amplifier can play are shown.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(Text(genre.name))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ station: PlayItem) -> some View {
        StationRow(station: station, vm: vm, favorites: $favorites, close: close)
    }

    private func load() async {
        failure = nil
        do {
            found = try await RadioDirectory.stations(of: genre)
            if found.isEmpty { failure = String(localized: "No stations found.") }
        } catch {
            guard !Task.isCancelled else { return }
            failure = String(localized: "The station directory does not answer. Please try again later.")
        }
        isLoading = false
    }
}

/// A station to play, with "add to my stations" as swipe, menu and
/// VoiceOver action.
struct StationRow: View {
    let station: PlayItem
    @ObservedObject var vm: DeviceViewModel
    @Binding var favorites: [PlayItem]
    let close: () -> Void

    var body: some View {
        let isFavorite = favorites.contains { $0.url == station.url }
        let isCurrent = vm.currentItem?.url == station.url
        Button {
            vm.play([station])
            close()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isCurrent ? "speaker.wave.2.fill" : "radio")
                    .foregroundColor(.orange)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: station.title).foregroundColor(.white)
                    if !station.artist.isEmpty {
                        Text(verbatim: station.artist).font(.caption).foregroundColor(Color(white: 0.65))
                    }
                }
                Spacer(minLength: 0)
                if isFavorite {
                    Image(systemName: "star.fill").foregroundColor(.orange).font(.caption)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isFavorite ? Text("In my stations") : Text(verbatim: ""))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityHint("Plays this station on the amplifier")
        .swipeActions(edge: .leading) { favoriteButton(isFavorite: isFavorite) }
        .contextMenu { favoriteButton(isFavorite: isFavorite) }
        .accessibilityAction(named: isFavorite ? Text("Remove from my stations") : Text("Add to my stations")) {
            toggleFavorite()
        }
    }

    private func favoriteButton(isFavorite: Bool) -> some View {
        Button {
            toggleFavorite()
        } label: {
            if isFavorite {
                Label("Remove from my stations", systemImage: "star.slash")
            } else {
                Label("Add to my stations", systemImage: "star")
            }
        }
        .tint(.orange)
    }

    private func toggleFavorite() {
        if let i = favorites.firstIndex(where: { $0.url == station.url }) {
            favorites.remove(at: i)
            AccessibilityNotification.Announcement(String(localized: "Removed from my stations")).post()
        } else {
            favorites.append(station)
            AccessibilityNotification.Announcement(String(localized: "Added to my stations")).post()
        }
        UserDefaults.standard.favoriteStations = favorites
    }
}
