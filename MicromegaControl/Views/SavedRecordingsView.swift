import SwiftUI

/// The archive programs saved on the phone: play one on the amplifier,
/// share or delete it.
struct SavedRecordingsView: View {
    @ObservedObject var vm: DeviceViewModel
    @ObservedObject private var saved = SavedRecordings.shared
    /// Closes the radio sheet once a program plays.
    let close: () -> Void
    @State private var fetching: SavedRecording.ID?
    @State private var fetchError: String?

    var body: some View {
        List {
            Section {
                if saved.recordings.isEmpty {
                    Text("No saved programs yet. In Ö1 or Radio Steiermark, swipe left on a program and choose Save.")
                        .foregroundColor(Color(white: 0.65))
                } else {
                    if let fetchError {
                        Text(fetchError).foregroundColor(.orange)
                    }
                    ForEach(saved.recordings) { row($0) }
                }
            } footer: {
                Text(footer)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Saved programs")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { saved.reload() }
    }

    private var footer: String {
        var text = String(localized: "Also in the Files app: On My iPhone › Micromega Control.")
        if saved.cloudDirectory != nil, saved.recordings.contains(where: \.isInCloud) {
            text += " " + String(localized: "Programs with the cloud symbol are in iCloud Drive › Micromega Control.")
        }
        if let free = saved.freeSpace {
            text += " " + String(localized: "Free on this iPhone: \(free.formatted(.byteCount(style: .file)))")
        }
        return text
    }

    private func row(_ r: SavedRecording) -> some View {
        Button {
            play(r)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: r.title).foregroundColor(.white)
                    if !r.artist.isEmpty {
                        Text(verbatim: r.artist).font(.caption).foregroundColor(Color(white: 0.65))
                    }
                    Text(details(r)).font(.caption).foregroundColor(Color(white: 0.65))
                }
                Spacer(minLength: 0)
                if fetching == r.id {
                    ProgressView().accessibilityHidden(true)
                } else if r.isInCloud {
                    Image(systemName: saved.isLocal(r) ? "icloud" : "icloud.and.arrow.down")
                        .foregroundColor(.orange)
                        .accessibilityLabel(saved.isLocal(r) ? Text("In iCloud Drive") : Text("In iCloud Drive, not on this iPhone yet"))
                }
            }
        }
        .disabled(fetching != nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays this program on the amplifier")
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { saved.delete(r) } label: { Label("Delete", systemImage: "trash") }
        }
        .contextMenu {
            ShareLink(item: saved.fileURL(r)) { Label("Share", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) { saved.delete(r) } label: { Label("Delete", systemImage: "trash") }
        }
        .accessibilityAction(named: Text("Delete")) {
            saved.delete(r)
            AccessibilityNotification.Announcement(String(localized: "Deleted")).post()
        }
    }

    /// Plays all parts of the program; iCloud files not on this iPhone are fetched first.
    private func play(_ r: SavedRecording) {
        let (items, index) = saved.playItems(for: r)
        let parts = saved.recordings.filter { $0.broadcastID == r.broadcastID }
        guard parts.contains(where: { !saved.isLocal($0) }) else {
            vm.play(items, startAt: index)
            return close()
        }
        fetching = r.id
        fetchError = nil
        AccessibilityNotification.Announcement(String(localized: "Loading from iCloud")).post()
        Task {
            defer { fetching = nil }
            do {
                for part in parts { try await saved.fetchFromCloud(part) }
                vm.play(items, startAt: index)
                close()
            } catch {
                let message = String(localized: "The program could not be loaded from iCloud: \(error.localizedDescription)")
                fetchError = message
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    /// "59 min · 86 MB".
    private func details(_ r: SavedRecording) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = r.duration >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .short
        let length = r.duration > 0 ? f.string(from: r.duration) : nil
        let bytes = saved.size(r)
        let size = bytes > 0 ? bytes.formatted(.byteCount(style: .file)) : nil
        return [length, size].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
