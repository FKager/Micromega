import SwiftUI

/// Station list: own favorites, built-in stations and a directory search.
struct RadioView: View {
    @ObservedObject var vm: DeviceViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var favorites = UserDefaults.standard.favoriteStations
    @State private var query = ""
    @State private var results: [PlayItem] = []
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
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
                        ForEach(ArchiveStation.all) { station in
                            NavigationLink {
                                ArchiveView(station: station, vm: vm, close: { dismiss() })
                            } label: {
                                Label {
                                    Text(verbatim: station.name).foregroundColor(.white)
                                } icon: {
                                    Image(systemName: "clock.arrow.circlepath").foregroundColor(.orange)
                                }
                            }
                            .accessibilityHint("Shows the programs of the last 30 days")
                        }
                    } header: {
                        Text("Listen again")
                    }
                    Section("ORF") {
                        ForEach(RadioDirectory.orf) { stationRow($0) }
                    }
                    Section("More stations") {
                        ForEach(RadioDirectory.others) { stationRow($0) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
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

    private func stationRow(_ station: PlayItem) -> some View {
        let isFavorite = favorites.contains { $0.url == station.url }
        let isCurrent = vm.currentItem?.url == station.url
        return Button {
            vm.play([station])
            dismiss()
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
        .swipeActions(edge: .leading) { favoriteButton(station, isFavorite: isFavorite) }
        .contextMenu { favoriteButton(station, isFavorite: isFavorite) }
        .accessibilityAction(named: isFavorite ? Text("Remove from my stations") : Text("Add to my stations")) {
            toggleFavorite(station)
        }
    }

    private func favoriteButton(_ station: PlayItem, isFavorite: Bool) -> some View {
        Button {
            toggleFavorite(station)
        } label: {
            if isFavorite {
                Label("Remove from my stations", systemImage: "star.slash")
            } else {
                Label("Add to my stations", systemImage: "star")
            }
        }
        .tint(.orange)
    }

    private func toggleFavorite(_ station: PlayItem) {
        if let i = favorites.firstIndex(where: { $0.url == station.url }) {
            favorites.remove(at: i)
            AccessibilityNotification.Announcement(String(localized: "Removed from my stations")).post()
        } else {
            favorites.append(station)
            AccessibilityNotification.Announcement(String(localized: "Added to my stations")).post()
        }
        saveFavorites()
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
