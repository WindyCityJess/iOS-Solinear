//
//  SolNet.swift
//  Solinear for iOS
//
//  The network helper's control API (app/CONTRACT.md "Network helper") and, through it, a host's agent.
//  Calls block: use them off the main thread.
//

import Foundation

struct SolReply {
    let status: Int          // HTTP status, 0 = no answer
    let json: Any?

    var ok: Bool { status >= 200 && status < 300 }
    var dict: [String: Any] { json as? [String: Any] ?? [:] }
    /// The helper's or agent's own words for a failure, if it gave any.
    var error: String? { dict["error"] as? String }
}

final class SolNet {
    static let shared = SolNet()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    /// Starts the node if needed. nil = running.
    func start() -> String? {
        return SolNode.start()
    }

    func call(_ method: String, _ path: String, body: Any? = nil, timeout: TimeInterval = 10) -> SolReply {
        let port = SolNode.port()
        guard port > 0, let url = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            return SolReply(status: 0, json: nil)
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(SolNode.token())", forHTTPHeaderField: "Authorization")
        if let body = body {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        var reply = SolReply(status: 0, json: nil)
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: req) { data, response, _ in
            if let http = response as? HTTPURLResponse {
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
                reply = SolReply(status: http.statusCode, json: json)
            }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 2)
        return reply
    }

    /// A GET whose answer is not JSON (a host's wallpaper): status, body and the answer's headers.
    func raw(_ path: String, timeout: TimeInterval = 10) -> (status: Int, data: Data, headers: [AnyHashable: Any]) {
        let port = SolNode.port()
        guard port > 0, let url = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            return (0, Data(), [:])
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("Bearer \(SolNode.token())", forHTTPHeaderField: "Authorization")
        var answer: (status: Int, data: Data, headers: [AnyHashable: Any]) = (0, Data(), [:])
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: req) { data, response, _ in
            if let http = response as? HTTPURLResponse {
                answer = (http.statusCode, data ?? Data(), http.allHeaderFields)
            }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 2)
        return answer
    }

    /// A call to the agent of the host at `ip` (its tailnet address), relayed by the helper.
    func agent(_ method: String, _ ip: String, _ path: String, body: Any? = nil, timeout: TimeInterval = 30) -> SolReply {
        return call(method, "/peer/\(ip)/agent\(path)", body: body, timeout: timeout)
    }
}

/// One computer of the account, as the device list shows it.
struct SolHost {
    let name: String
    let ip: String
    let os: String           // "windows" | "mac"
    let direct: Bool
    let relayName: String?
    let shared: Bool
    let owner: String        // a shared PC's owner's login
    let aiControl: Bool
    let sleepOk: Bool        // /info "sleep": 1
    let wallpaper: String    // /info "wallpaper": its wallpaper's id, "" if none or not told
    var asleep = false       // known, but its Solinear does not answer
    var wakeable = false     // asleep, and a Solinear Waker is online to wake it
    var agents: [(id: String, label: String)] = []   // /info "agents": the AI agents it can run a task with (Agent mode on)
    var input = false        // /info "input": 1, it takes the phone as a controller (POST /input)
}

struct SolStatus {
    let state: String        // "NeedsLogin" | "Starting" | "Running"
    let login: String?
    let deviceName: String?
    let peers: [[String: Any]]

    init(_ reply: SolReply) {
        let d = reply.dict
        state = d["state"] as? String ?? "Starting"
        let me = d["self"] as? [String: Any]
        login = me?["login"] as? String
        deviceName = me?["name"] as? String
        peers = d["peers"] as? [[String: Any]] ?? []
    }
}
