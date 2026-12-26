import SwiftUI

/// The archive programs saved on the phone: play one on the amplifier,
/// share or delete it.
struct SavedRecordingsView: View {
    @ObservedObject var vm: DeviceViewModel
    @ObservedObject private var saved = SavedRecordings.shared
    /// Closes the radio sheet once a program plays.
    let close: () -> Void

    var body: some View {
        List {
            Section {
                if saved.recordings.isEmpty {
                    Text("No saved programs yet. In Ö1 or Radio Steiermark, swipe left on a program and choose Save.")
                        .foregroundColor(Color(white: 0.65))
                } else {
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
        if let free = saved.freeSpace {
            text += " " + String(localized: "Free on this iPhone: \(free.formatted(.byteCount(style: .file)))")
        }
        return text
    }

    private func row(_ r: SavedRecording) -> some View {
        Button {
            let (items, index) = saved.playItems(for: r)
            vm.play(items, startAt: index)
            close()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: r.title).foregroundColor(.white)
                Text(verbatim: r.artist).font(.caption).foregroundColor(Color(white: 0.65))
                Text(details(r)).font(.caption).foregroundColor(Color(white: 0.65))
            }
        }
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

    /// "59 min · 86 MB".
    private func details(_ r: SavedRecording) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = r.duration >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .short
        let size = saved.size(r).formatted(.byteCount(style: .file))
        return [f.string(from: r.duration), size].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
