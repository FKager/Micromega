import Foundation

/// One device set up in the Harmony app, with its infrared commands.
struct HarmonyDevice: Identifiable, Hashable {
    let id: String
    let label: String
    let manufacturer: String
    let model: String
    let groups: [HarmonyCommandGroup]

    var commands: [HarmonyCommand] { groups.flatMap(\.commands) }

    func command(named names: [String]) -> HarmonyCommand? {
        for name in names {
            if let c = commands.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return c }
        }
        return nil
    }

    var volumeUp: HarmonyCommand? { command(named: ["VolumeUp"]) }
    var volumeDown: HarmonyCommand? { command(named: ["VolumeDown"]) }
    var mute: HarmonyCommand? { command(named: ["Mute", "MuteToggle"]) }
    var powerToggle: HarmonyCommand? { command(named: ["PowerToggle", "Power"]) }
    var powerOn: HarmonyCommand? { command(named: ["PowerOn"]) }
    var powerOff: HarmonyCommand? { command(named: ["PowerOff"]) }

    /// Whether this is most likely the amplifier.
    var looksLikeMicromega: Bool {
        "\(manufacturer) \(label) \(model)".lowercased().contains("micromega")
            || label.lowercased().contains("m-one")
    }
}

struct HarmonyCommandGroup: Hashable {
    let name: String
    let commands: [HarmonyCommand]
}

struct HarmonyCommand: Identifiable, Hashable {
    var id: String { name }
    let name: String     // e.g. "VolumeUp"
    let label: String    // e.g. "Volume Up"
    let action: String   // JSON the hub expects back when sending
}

enum HarmonyError: LocalizedError {
    case unreachable
    case badResponse
    case timeout

    var errorDescription: String? {
        switch self {
        case .unreachable: return String(localized: "The Harmony Hub does not answer.")
        case .badResponse: return String(localized: "The Harmony Hub sent an unexpected answer.")
        case .timeout:     return String(localized: "The Harmony Hub did not answer in time.")
        }
    }
}

/// Talks to a Logitech Harmony Hub on the local network (no cloud):
/// HTTP on port 8088 for the hub id, then a WebSocket for the device list
/// and for sending infrared commands.
actor HarmonyHub {
    nonisolated let host: String
    private var remoteID: String?
    private var socket: URLSessionWebSocketTask?
    private var pending: [String: CheckedContinuation<[String: Any], Error>] = [:]
    private var nextID = 1
    private let session: URLSession

    init(host: String) {
        self.host = host
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        session = URLSession(configuration: config)
    }

    // MARK: - Public

    /// The hub's remote id; also used to check that a host is a Harmony Hub.
    func provision() async throws -> String {
        if let remoteID { return remoteID }
        #if DEBUG
        if host == DemoAmplifier.host { remoteID = "demo"; return "demo" }
        #endif
        guard let url = URL(string: "http://\(host):8088/") else { throw HarmonyError.unreachable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("http://sl.dhg.myharmony.com", forHTTPHeaderField: "Origin")
        request.httpBody = Data(#"{"id":1,"cmd":"setup.account?getProvisionInfo","timeout":90000}"#.utf8)
        let data: Data
        do { (data, _) = try await session.data(for: request) } catch { throw HarmonyError.unreachable }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = json["data"] as? [String: Any],
              let id = info["activeRemoteId"].map({ "\($0)" }), !id.isEmpty else { throw HarmonyError.badResponse }
        remoteID = id
        return id
    }

    /// All devices set up on the hub, with their commands.
    func devices() async throws -> [HarmonyDevice] {
        #if DEBUG
        if host == DemoAmplifier.host { return DemoAmplifier.harmonyDevices }
        #endif
        let data = try await send("vnd.logitech.harmony/vnd.logitech.harmony.engine?config", params: ["verb": "get"])
        guard let list = data["device"] as? [[String: Any]] else { throw HarmonyError.badResponse }
        return list.compactMap(Self.device(from:))
    }

    /// Presses and releases one button, like a short press on the remote.
    func press(_ command: HarmonyCommand) async throws {
        #if DEBUG
        if host == DemoAmplifier.host { DemoAmplifier.harmonyPressed(command.name); return }
        #endif
        let cmd = "vnd.logitech.harmony/vnd.logitech.harmony.engine?holdAction"
        let start = Int(Date().timeIntervalSince1970 * 1000)
        try await fire(cmd, params: ["status": "press", "timestamp": "0", "verb": "render", "action": command.action])
        try await Task.sleep(for: .milliseconds(100))
        let held = Int(Date().timeIntervalSince1970 * 1000) - start
        try await fire(cmd, params: ["status": "release", "timestamp": "\(held)", "verb": "render", "action": command.action])
    }

    func close() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        failAll(HarmonyError.unreachable)
    }

    // MARK: - WebSocket

    private func connectIfNeeded() async throws -> URLSessionWebSocketTask {
        if let socket, socket.state == .running { return socket }
        let id = try await provision()
        guard let url = URL(string: "ws://\(host):8088/?domain=svcs.myharmony.com&hubId=\(id)") else {
            throw HarmonyError.unreachable
        }
        let task = session.webSocketTask(with: url)
        task.resume()
        socket = task
        receive(on: task)
        return task
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            Task { await self.handle(result, task: task) }
        }
    }

    private func handle(_ result: Result<URLSessionWebSocketTask.Message, Error>, task: URLSessionWebSocketTask) {
        switch result {
        case .failure:
            if socket === task { socket = nil }
            failAll(HarmonyError.unreachable)
        case .success(let message):
            let data: Data?
            switch message {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: data = nil
            }
            if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let id = json["id"].map({ "\($0)" }), let continuation = pending.removeValue(forKey: id) {
                let code = (json["code"] as? Int) ?? Int("\(json["code"] ?? 200)") ?? 200
                if code >= 400 {
                    continuation.resume(throwing: HarmonyError.badResponse)
                } else {
                    continuation.resume(returning: json["data"] as? [String: Any] ?? [:])
                }
            }
            receive(on: task)
        }
    }

    private func failAll(_ error: Error) {
        let waiting = pending
        pending = [:]
        waiting.values.forEach { $0.resume(throwing: error) }
    }

    private func message(_ cmd: String, params: [String: Any], id: String) throws -> String {
        let body: [String: Any] = ["hubId": remoteID ?? "", "timeout": 30,
                                   "hbus": ["cmd": cmd, "id": id, "params": params]]
        return String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
    }

    /// Sends a request and waits for the answer with the same id.
    private func send(_ cmd: String, params: [String: Any]) async throws -> [String: Any] {
        let task = try await connectIfNeeded()
        let id = "\(nextID)"; nextID += 1
        let text = try message(cmd, params: params, id: id)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            task.send(.string(text)) { [weak self] error in
                guard let error, let self else { return }
                Task { await self.fail(id, error) }
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                await self?.fail(id, HarmonyError.timeout)
            }
        }
    }

    /// Sends without waiting for an answer (button presses get none, or a late one).
    private func fire(_ cmd: String, params: [String: Any]) async throws {
        let task = try await connectIfNeeded()
        let id = "\(nextID)"; nextID += 1
        try await task.send(.string(try message(cmd, params: params, id: id)))
    }

    private func fail(_ id: String, _ error: Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    // MARK: - Parsing

    static func device(from d: [String: Any]) -> HarmonyDevice? {
        guard let id = d["id"].map({ "\($0)" }) else { return nil }
        let groups = (d["controlGroup"] as? [[String: Any]] ?? []).map { g in
            HarmonyCommandGroup(name: g["name"] as? String ?? "", commands: (g["function"] as? [[String: Any]] ?? []).compactMap { f in
                guard let name = f["name"] as? String, let action = f["action"] as? String else { return nil }
                return HarmonyCommand(name: name, label: f["label"] as? String ?? name, action: action)
            })
        }
        return HarmonyDevice(id: id, label: d["label"] as? String ?? "", manufacturer: d["manufacturer"] as? String ?? "",
                             model: d["model"] as? String ?? "", groups: groups)
    }
}

/// Address of the Harmony Hub and the id of the amplifier set up on it.
enum HarmonySetting {
    static let hostKey = "harmonyHub"
    static let deviceKey = "harmonyDevice"
    static var host: String {
        get { UserDefaults.standard.string(forKey: hostKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: hostKey) }
    }
    static var deviceID: String {
        get { UserDefaults.standard.string(forKey: deviceKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: deviceKey) }
    }
}
