import Foundation
import UIKit

/// A saved part of an archive program: one file in the app's Documents
/// folder, which the Files app shows under "On My iPhone › Micromega Control".
struct SavedRecording: Identifiable, Hashable, Codable {
    /// File name in the Documents folder, e.g. "Ö1 2026-12-24 18.59 Abendjournal.mp3".
    var file: String
    /// The program it belongs to (`ArchiveBroadcast.id`); parts share it.
    var broadcastID: String
    var title: String
    /// "Ö1, Thu, 24 Dec, 18:59".
    var artist: String
    var artworkURL: URL?
    var duration: Double
    var start: Date
    var part: Int = 0
    /// In iCloud Drive (the app's folder there) rather than on this iPhone.
    var inCloud: Bool? = nil

    var id: String { file }
    var isInCloud: Bool { inCloud == true }
}

/// Saves archive programs (Ö1, Radio Steiermark) on the phone, to keep them
/// beyond the archive's 30 days and to play them without the internet.
///
/// Downloads run in a background URL session: they go on while the app is
/// in the background or suspended, and iOS wakes the app when they are done.
@MainActor
final class SavedRecordings: NSObject, ObservableObject {
    static let shared = SavedRecordings()
    static let sessionID = "it.a11y.MicroController.saved-recordings"

    /// Saved parts, newest program first.
    @Published private(set) var recordings: [SavedRecording] = []
    /// Programs being saved, by `ArchiveBroadcast.id`: how much is done, 0…1.
    @Published private(set) var progress: [String: Double] = [:]
    /// The last download that failed, for the archive screen to show.
    @Published var failure: String?

    let directory: URL
    /// The app's folder in iCloud Drive ("Micromega Control"); nil while
    /// iCloud is off, not signed in, or not looked up yet.
    @Published private(set) var cloudDirectory: URL?
    /// The setting "Save in iCloud Drive".
    static let cloudKey = "saveToICloud"
    /// New programs go to iCloud Drive: the setting is on and iCloud is there.
    var savesToCloud: Bool { UserDefaults.standard.bool(forKey: Self.cloudKey) && cloudDirectory != nil }
    private let indexFile: URL
    private var session: URLSession!
    /// Bytes written and expected per download task, by task id.
    private var taskBytes: [Int: (broadcast: String, written: Int64, expected: Int64)] = [:]
    /// Parts still downloading per program.
    private var pending: [String: Int] = [:]
    /// Given by iOS when it woke the app for finished downloads.
    var backgroundCompletion: (() -> Void)?

    /// What a download task saves; kept in its `taskDescription`.
    private struct Job: Codable {
        var recording: SavedRecording
    }

    /// `cloudDirectory` stands in for iCloud Drive in tests; the app looks it up.
    init(directory: URL? = nil, configuration: URLSessionConfiguration? = nil, cloudDirectory: URL? = nil) {
        let fm = FileManager.default
        self.directory = directory ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let support = directory?.appendingPathComponent(".index", isDirectory: true)
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? fm.createDirectory(at: self.directory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        indexFile = support.appendingPathComponent("saved-recordings.json")
        super.init()
        let config = configuration ?? {
            let c = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
            c.sessionSendsLaunchEvents = true
            c.isDiscretionary = false
            return c
        }()
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        if let cloudDirectory {
            try? fm.createDirectory(at: cloudDirectory, withIntermediateDirectories: true)
            self.cloudDirectory = cloudDirectory
        }
        reload()
        resumeRunningTasks()
        if directory == nil { lookUpCloud() }
    }

    /// Finds the app's iCloud Drive folder (slow the first time: off the main thread).
    func lookUpCloud() {
        Task.detached(priority: .utility) {
            let container = FileManager.default.url(forUbiquityContainerIdentifier: nil)
            let documents = container?.appendingPathComponent("Documents", isDirectory: true)
            if let documents { try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true) }
            await MainActor.run {
                self.cloudDirectory = documents
                self.reload()
            }
        }
    }

    // MARK: - Asking

    func isSaved(_ broadcast: ArchiveBroadcast) -> Bool {
        recordings.contains { $0.broadcastID == broadcast.id }
    }

    func isSaving(_ broadcast: ArchiveBroadcast) -> Bool { progress[broadcast.id] != nil }

    /// The address to play a saved part from (served by `StreamRelay`).
    func fileURL(_ recording: SavedRecording) -> URL {
        (recording.isInCloud ? cloudDirectory ?? directory : directory).appendingPathComponent(recording.file)
    }

    /// The file is on this iPhone (an iCloud file may be only in iCloud for now:
    /// iOS keeps an empty placeholder under its name, or a ".Name.mp3.icloud" one).
    func isLocal(_ recording: SavedRecording) -> Bool {
        let url = fileURL(recording)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard recording.isInCloud,
              let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
                .ubiquitousItemDownloadingStatus else { return true }
        return status == .current || status == .downloaded
    }

    /// Fetches an iCloud file that is not on this iPhone; waits up to two minutes.
    func fetchFromCloud(_ recording: SavedRecording) async throws {
        let url = fileURL(recording)
        guard !isLocal(recording) else { return }
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
        for _ in 0..<240 {
            try await Task.sleep(for: .milliseconds(500))
            if isLocal(recording) { return }
        }
        throw CocoaError(.ubiquitousFileUnavailable)
    }

    /// All parts of the program `recording` belongs to, in order, as play items.
    func playItems(for recording: SavedRecording) -> (items: [PlayItem], index: Int) {
        let parts = recordings.filter { $0.broadcastID == recording.broadcastID }.sorted { $0.part < $1.part }
        let items = parts.map {
            PlayItem(id: "saved-\($0.file)", title: $0.title, artist: $0.artist, url: fileURL($0),
                     artworkURL: $0.artworkURL, duration: $0.duration)
        }
        return (items, parts.firstIndex(of: recording) ?? 0)
    }

    /// Free space on the phone, for the saved list's footer.
    var freeSpace: Int64? {
        (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    func size(_ recording: SavedRecording) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: fileURL(recording).path))?[.size] as? Int64) ?? 0
    }

    // MARK: - Saving

    /// Saves every part of `broadcast` (the items `ORFArchive.items(for:)` gave).
    func save(_ broadcast: ArchiveBroadcast, station: ArchiveStation, items: [PlayItem]) {
        guard !isSaved(broadcast), !isSaving(broadcast), !items.isEmpty else { return }
        failure = nil
        progress[broadcast.id] = 0
        pending[broadcast.id] = items.count
        pendingTotal[broadcast.id] = items.count
        let toCloud = savesToCloud
        var taken = Set(recordings.map(\.file))
        for (i, item) in items.enumerated() {
            let name = Self.fileName(station: station, start: broadcast.start, title: broadcast.title,
                                     part: items.count > 1 ? i + 1 : nil, of: items.count,
                                     ext: item.url.pathExtension.isEmpty ? "mp3" : item.url.pathExtension,
                                     taken: taken.union(existingFiles(in: directory)).union(existingFiles(in: cloudDirectory)))
            taken.insert(name)
            let recording = SavedRecording(file: name, broadcastID: broadcast.id, title: item.title,
                                           artist: item.artist, artworkURL: item.artworkURL,
                                           duration: item.duration, start: broadcast.start, part: i,
                                           inCloud: toCloud ? true : nil)
            let task = session.downloadTask(with: item.url)
            task.taskDescription = (try? JSONEncoder().encode(Job(recording: recording)))
                .flatMap { String(data: $0, encoding: .utf8) }
            taskBytes[task.taskIdentifier] = (broadcast.id, 0, 0)
            task.resume()
        }
        RelayLog.shared.add("saving \(broadcast.title): \(items.count) part(s)")
    }

    /// Stops saving `broadcast` and drops what was saved of it.
    func cancel(_ broadcast: ArchiveBroadcast) {
        session.getAllTasks { tasks in
            MainActor.assumeIsolated {
                for task in tasks where Self.job(of: task)?.recording.broadcastID == broadcast.id { task.cancel() }
                self.removeRecordings(of: broadcast.id)
                self.finishProgress(broadcast.id)
            }
        }
    }

    func delete(_ recording: SavedRecording) {
        removeRecordings(of: recording.broadcastID)
    }

    private func removeRecordings(of broadcastID: String) {
        for r in recordings where r.broadcastID == broadcastID {
            try? FileManager.default.removeItem(at: fileURL(r))
        }
        recordings.removeAll { $0.broadcastID == broadcastID }
        writeIndex()
    }

    /// "Ö1 2026-12-24 18.59 Abendjournal (2 von 3).mp3", unique in `taken`.
    static func fileName(station: ArchiveStation, start: Date, title: String, part: Int?, of count: Int,
                         ext: String, taken: Set<String>) -> String {
        var style = Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
            timeZone: ORFArchive.vienna, calendar: ORFArchive.calendar)
        style.locale = Locale(identifier: "en_US_POSIX")
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        var clean = title.components(separatedBy: forbidden).joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        if clean.count > 80 { clean = String(clean.prefix(80)).trimmingCharacters(in: .whitespaces) }
        var base = "\(station.name) \(start.formatted(style))"
        if !clean.isEmpty { base += " \(clean)" }
        if let part { base += String(localized: " (\(part) of \(count))") }
        var name = "\(base).\(ext)"
        var n = 2
        while taken.contains(name) {
            name = "\(base) \(n).\(ext)"
            n += 1
        }
        return name
    }

    // MARK: - Index

    /// File names in `folder`; an iCloud file not on this iPhone yet
    /// (".Name.mp3.icloud") counts under its own name.
    func existingFiles(in folder: URL?) -> Set<String> {
        guard let folder else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(names.map { name in
            guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return name }
            return String(name.dropFirst().dropLast(".icloud".count))
        })
    }

    static let audioExtensions: Set<String> = ["mp3", "aac", "m4a"]

    /// Reads the index, drops parts whose file is gone (deleted in Files) and
    /// adds audio files that came by other ways (another device's iCloud
    /// saves, files copied into the folder), titled by their name.
    func reload() {
        let stored = (try? Data(contentsOf: indexFile)).flatMap { try? JSONDecoder().decode([SavedRecording].self, from: $0) } ?? []
        let local = existingFiles(in: directory)
        let cloud = existingFiles(in: cloudDirectory)
        // Keep iCloud entries while iCloud is not looked up yet.
        var kept = stored.filter { $0.isInCloud ? (cloudDirectory == nil || cloud.contains($0.file)) : local.contains($0.file) }
        let known = Set(kept.map { "\($0.isInCloud)/\($0.file)" })
        for (names, folder, inCloud) in [(local, directory, false), (cloud, cloudDirectory, true)] {
            guard let folder else { continue }
            for name in names.sorted() where Self.audioExtensions.contains((name as NSString).pathExtension.lowercased())
                && !known.contains("\(inCloud)/\(name)") {
                let url = folder.appendingPathComponent(name)
                let date = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
                kept.append(SavedRecording(file: name, broadcastID: "file:\(inCloud ? "cloud" : "local")/\(name)",
                                           title: (name as NSString).deletingPathExtension, artist: "",
                                           duration: 0, start: date, inCloud: inCloud ? true : nil))
            }
        }
        let sorted = kept.sorted { ($0.start, -$0.part) > ($1.start, -$1.part) }
        let changed = sorted != recordings
        recordings = sorted
        if changed || kept.count != stored.count { writeIndex() }
    }

    private func writeIndex() {
        if let data = try? JSONEncoder().encode(recordings) { try? data.write(to: indexFile, options: .atomic) }
    }

    private func add(_ recording: SavedRecording) {
        recordings.removeAll { $0.file == recording.file }
        recordings.append(recording)
        recordings.sort { ($0.start, -$0.part) > ($1.start, -$1.part) }
        writeIndex()
    }

    // MARK: - Progress

    private static func job(of task: URLSessionTask) -> Job? {
        task.taskDescription.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Job.self, from: $0) }
    }

    /// After a relaunch: show the downloads iOS kept running.
    private func resumeRunningTasks() {
        session.getAllTasks { tasks in
            MainActor.assumeIsolated {
                for task in tasks where task.state == .running || task.state == .suspended {
                    guard let job = Self.job(of: task) else { continue }
                    let id = job.recording.broadcastID
                    self.taskBytes[task.taskIdentifier] = (id, task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
                    self.pending[id, default: 0] += 1
                    self.progress[id] = self.progress[id] ?? 0
                }
                for (id, count) in self.pending { self.pendingTotal[id] = count }
                for id in Set(self.taskBytes.values.map(\.broadcast)) { self.updateProgress(id) }
            }
        }
    }

    private func updateProgress(_ broadcastID: String) {
        guard progress[broadcastID] != nil else { return }
        let parts = taskBytes.values.filter { $0.broadcast == broadcastID }
        let expected = parts.reduce(Int64(0)) { $0 + max($1.expected, 0) }
        let written = parts.reduce(Int64(0)) { $0 + $1.written }
        let done = (pendingTotal[broadcastID] ?? parts.count) - parts.count
        let total = Double(pendingTotal[broadcastID] ?? max(parts.count, 1))
        let running = expected > 0 ? Double(written) / Double(expected) * Double(parts.count) : 0
        progress[broadcastID] = min(1, (Double(done) + running) / total)
    }

    /// Parts a program had when its saving began (for the progress).
    private var pendingTotal: [String: Int] = [:]

    private func finishProgress(_ broadcastID: String) {
        progress[broadcastID] = nil
        pending[broadcastID] = nil
        pendingTotal[broadcastID] = nil
        taskBytes = taskBytes.filter { $0.value.broadcast != broadcastID }
    }

    private func partDone(_ task: URLSessionTask, broadcastID: String) {
        taskBytes[task.taskIdentifier] = nil
        let left = (pending[broadcastID] ?? 1) - 1
        pending[broadcastID] = left
        if left <= 0 { finishProgress(broadcastID) } else { updateProgress(broadcastID) }
    }
}

extension SavedRecordings: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        MainActor.assumeIsolated {
            guard let id = taskBytes[downloadTask.taskIdentifier]?.broadcast
                    ?? Self.job(of: downloadTask)?.recording.broadcastID else { return }
            taskBytes[downloadTask.taskIdentifier] = (id, totalBytesWritten, totalBytesExpectedToWrite)
            updateProgress(id)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // The temporary file is gone once this returns: move it now.
        MainActor.assumeIsolated {
            guard let job = Self.job(of: downloadTask) else { return }
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(status) else {
                RelayLog.shared.add("saving failed: HTTP \(status) for \(job.recording.file)")
                return
            }
            if job.recording.isInCloud, cloudDirectory == nil {
                // Woken for a finished download before iCloud was looked up: look it up now.
                cloudDirectory = FileManager.default.url(forUbiquityContainerIdentifier: nil)?
                    .appendingPathComponent("Documents", isDirectory: true)
            }
            var recording = job.recording
            if recording.isInCloud, cloudDirectory == nil { recording.inCloud = nil }  // iCloud gone: keep it here
            let target = fileURL(recording)
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: location, to: target)
                add(recording)
                RelayLog.shared.add("saved \(recording.file)\(recording.isInCloud ? " in iCloud" : "")")
            } catch {
                RelayLog.shared.add("saving failed: \(error.localizedDescription)")
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            guard let job = Self.job(of: task) else { return }
            let id = job.recording.broadcastID
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 200
            let cancelled = (error as? URLError)?.code == .cancelled
            if (error != nil || !(200..<300).contains(status)) && !cancelled {
                // One part missing makes the program incomplete: drop the rest of it.
                for other in taskBytes where other.value.broadcast == id && other.key != task.taskIdentifier {
                    session.getAllTasks { tasks in tasks.first { $0.taskIdentifier == other.key }?.cancel() }
                }
                removeRecordings(of: id)
                finishProgress(id)
                let reason = error?.localizedDescription ?? HTTPURLResponse.localizedString(forStatusCode: status)
                failure = String(localized: "“\(job.recording.title)” could not be saved: \(reason)")
                RelayLog.shared.add("saving failed: \(reason)")
                return
            }
            guard progress[id] != nil else { return }
            partDone(task, broadcastID: id)
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundCompletion?()
            backgroundCompletion = nil
        }
    }
}

/// Hands iOS's wake-up for finished downloads to `SavedRecordings`.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions
                     launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = SavedRecordings.shared
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == SavedRecordings.sessionID else { return completionHandler() }
        SavedRecordings.shared.backgroundCompletion = completionHandler
    }
}
