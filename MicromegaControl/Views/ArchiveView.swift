import SwiftUI

/// Past programs of a radio station (Ö1, Radio Steiermark) or the sound of a
/// TV channel's programs (3sat): pick a day, then a program.
struct ArchiveView: View {
    let station: ArchiveStation
    @ObservedObject var vm: DeviceViewModel
    @ObservedObject private var saved = SavedRecordings.shared
    /// Closes the whole radio sheet once a program of the day plays.
    let close: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var day: Date
    @State private var broadcasts: [ArchiveBroadcast] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var opening: ArchiveBroadcast.ID?
    @State private var openError: String?
    @State private var filter = ""
    /// TV: play the audio description where a program has one.
    @AppStorage("tvAudioDescription") private var audioDescription = true

    /// Opens at `day`, or at today once that day left the archive.
    init(station: ArchiveStation, day: Date, vm: DeviceViewModel, close: @escaping () -> Void) {
        self.station = station
        self.vm = vm
        self.close = close
        let days = ORFArchive.availableDays()
        _day = State(initialValue: days.contains(day) ? day : days.first!)
    }

    private var archive: any BroadcastArchive { station.archive }

    private var shown: [ArchiveBroadcast] {
        let text = filter.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return broadcasts }
        return broadcasts.filter {
            $0.title.localizedCaseInsensitiveContains(text) || $0.plainSubtitle.localizedCaseInsensitiveContains(text)
        }
    }

    var body: some View {
        List {
            Group {
                Section {
                    HStack {
                        dayButton(older: true)
                        Spacer(minLength: 0)
                        Picker("Day", selection: $day) {
                            ForEach(ORFArchive.availableDays(), id: \.self) { Text(verbatim: Self.dayLabel($0)).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(.orange)
                        Spacer(minLength: 0)
                        dayButton(older: false)
                            // Of several controls in a row only the first gets the action below.
                            .accessibilityAction(.escape) { dismiss() }
                    }
                    if station.isTV {
                        Toggle("Audio description", isOn: $audioDescription)
                            .tint(.orange)
                            .accessibilityHint("Plays the version for blind people where a program has one")
                    }
                }
                Section {
                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView().accessibilityHidden(true)
                            Text("Loading programs…")
                        }
                    } else if let loadError {
                        Text(loadError).foregroundColor(.gray)
                    } else if broadcasts.isEmpty {
                        Text("No programs to play again on this day.").foregroundColor(.gray)
                    } else if shown.isEmpty {
                        Text("No program matches the search.").foregroundColor(.gray)
                    } else {
                        if let message = openError ?? (station.isTV ? nil : saved.failure) {
                            Text(message).foregroundColor(.orange)
                        }
                        ForEach(shown) { row($0) }
                    }
                } footer: {
                    if station.isTV {
                        Text("The sound of the programs of the last 30 days. Keep the app open while listening.")
                    } else {
                        Text("Programs of the last 30 days. Keep the app open while listening.")
                    }
                }
            }
            // VoiceOver's "back" (a Z with two fingers). On the rows: on the
            // list or the navigation stack it never reaches them.
            .accessibilityAction(.escape) { dismiss() }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(Text(verbatim: station.name))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, prompt: Text("Search programs"))
        .task(id: day) { await load() }
    }

    /// The day before (`older`) or after the shown one, if the archive has it.
    private func neighbourDay(older: Bool) -> Date? {
        let days = ORFArchive.availableDays()  // newest first
        guard let i = days.firstIndex(of: day) else { return nil }
        let j = older ? i + 1 : i - 1
        return days.indices.contains(j) ? days[j] : nil
    }

    private func dayButton(older: Bool) -> some View {
        let target = neighbourDay(older: older)
        return Button {
            if let target { day = target }
        } label: {
            Image(systemName: older ? "chevron.left" : "chevron.right")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(.orange)
        .disabled(target == nil)
        .accessibilityLabel(older ? Text("Previous Day") : Text("Next Day"))
    }

    private func row(_ b: ArchiveBroadcast) -> some View {
        Button {
            open(b)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(b.start, format: ORFArchive.timeStyle)
                    .font(.body.monospacedDigit())
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: b.title).foregroundColor(.white)
                    if !b.plainSubtitle.isEmpty {
                        Text(verbatim: b.plainSubtitle).font(.caption).foregroundColor(Color(white: 0.65)).lineLimit(3)
                    }
                    Text(Self.duration(b)).font(.caption).foregroundColor(Color(white: 0.65))
                }
                Spacer(minLength: 0)
                if opening == b.id {
                    ProgressView().accessibilityHidden(true)
                } else if let done = saved.progress[b.id] {
                    Text(done, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.orange)
                        .accessibilityLabel(Text("Saving, \(Int(done * 100)) percent"))
                } else if saved.isSaved(b) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundColor(.orange)
                        .accessibilityLabel(Text("Saved"))
                }
            }
        }
        .disabled(opening != nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays this program on the amplifier")
        .modifier(SaveActions(enabled: !station.isTV && b.isOnDemand, title: saveTitle(b)) { toggleSave(b) })
    }

    /// "Save", "Stop saving", or nil once saved.
    private func saveTitle(_ b: ArchiveBroadcast) -> LocalizedStringKey? {
        if saved.isSaving(b) { return "Stop saving" }
        return saved.isSaved(b) ? nil : "Save"
    }

    private func toggleSave(_ b: ArchiveBroadcast) {
        if saved.isSaving(b) {
            saved.cancel(b)
            AccessibilityNotification.Announcement(String(localized: "Saving stopped")).post()
            return
        }
        guard !saved.isSaved(b) else { return }
        openError = nil
        Task {
            do {
                let items = try await archive.items(for: b, audioDescription: false)
                saved.save(b, station: station, items: items)
                AccessibilityNotification.Announcement(String(localized: "Saving \(b.title)")).post()
            } catch {
                let message = String(localized: "This program cannot be saved: \(error.localizedDescription)")
                openError = message
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    private func load() async {
        // An error belongs to the day it happened on.
        openError = nil
        isLoading = true
        loadError = nil
        do {
            let found = try await archive.broadcasts(on: day, now: Date())
            guard !Task.isCancelled else { return }
            broadcasts = found
        } catch {
            guard !Task.isCancelled else { return }
            broadcasts = []
            loadError = station.isTV
                ? String(localized: "The mediathek does not answer. Please try again later.")
                : String(localized: "The ORF archive does not answer. Please try again later.")
        }
        isLoading = false
    }

    private func open(_ b: ArchiveBroadcast) {
        opening = b.id
        openError = nil
        Task {
            defer { opening = nil }
            do {
                let items = try await archive.items(for: b, audioDescription: audioDescription)
                vm.play(items)
                close()
            } catch {
                let message = String(localized: "This program cannot be played: \(error.localizedDescription)")
                openError = message
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    /// "Today", "Yesterday", "Thu, 3 Dec".
    static func dayLabel(_ day: Date) -> String {
        let calendar = ORFArchive.calendar
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        var style = Date.FormatStyle(timeZone: ORFArchive.vienna).weekday(.abbreviated).day().month(.abbreviated)
        style.calendar = calendar
        return day.formatted(style)
    }

    /// "1 hr, 25 min".
    static func duration(_ b: ArchiveBroadcast) -> String {
        let seconds = max(0, b.end.timeIntervalSince(b.start))
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .short
        return f.string(from: seconds) ?? ""
    }
}

/// "Save" / "Stop saving" on an archive row: swipe, long press and a
/// VoiceOver action.
private struct SaveActions: ViewModifier {
    let enabled: Bool
    let title: LocalizedStringKey?
    let action: () -> Void

    func body(content: Content) -> some View {
        if enabled, let title {
            content
                .swipeActions(edge: .trailing) {
                    Button(action: action) { Label(title, systemImage: "arrow.down.circle") }.tint(.orange)
                }
                .contextMenu {
                    Button(action: action) { Label(title, systemImage: "arrow.down.circle") }
                }
                .accessibilityAction(named: Text(title), action)
        } else {
            content
        }
    }
}
