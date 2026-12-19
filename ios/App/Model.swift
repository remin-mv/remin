// Remin Host - the public Remin app for any Vast.ai host (17 Dec 2026).
// It talks only to the Remin agent on the host's own PC (remin_agent.py): GET /api/state,
// POST /api/mode/<off|silent|medium|high>, POST /api/control/<on|off>, header X-Remin-Token.
import Foundation
import SwiftUI

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func d(_ k: String) -> JSON { self[k] as? JSON ?? [:] }
    func n(_ k: String) -> Double? { (self[k] as? NSNumber)?.doubleValue }
    func s(_ k: String) -> String { self[k] as? String ?? "" }
    func a(_ k: String) -> [Any] { self[k] as? [Any] ?? [] }
    func b(_ k: String) -> Bool { self[k] as? Bool ?? false }
}

enum Pal {
    static let bg = Color(red: 0.06, green: 0.063, blue: 0.07)
    static let card = Color(red: 0.11, green: 0.115, blue: 0.125)
    static let card2 = Color(red: 0.15, green: 0.155, blue: 0.17)
    static let blue = Color(red: 0.23, green: 0.55, blue: 0.92)
    static let red = Color(red: 0.94, green: 0.27, blue: 0.27)
    static let green = Color(red: 0.13, green: 0.70, blue: 0.37)
    static let orange = Color(red: 0.96, green: 0.45, blue: 0.09)
    static let yellow = Color(red: 0.98, green: 0.80, blue: 0.08)
    static let off = Color(red: 0.185, green: 0.19, blue: 0.21)
    static let mu = Color(white: 0.55)
    static func level(_ id: String) -> Color {
        switch id {
        case "silent": return blue
        case "medium": return green
        case "high": return red
        default: return off
        }
    }
}

struct Host: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var address: String
    var token: String
    var demo = false
    var vast: Bool? = nil        // true = a Vast account (API key in the Keychain), no agent on a PC
    var isVast: Bool { vast == true }
}

/// The Vast API key lives only in this iPhone's Keychain.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "remin.vast", kSecAttrAccount as String: account]
    }
    static func set(_ value: String, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        var add = query(account)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
    static func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ account: String) { SecItemDelete(query(account) as CFDictionary) }
}

@MainActor
final class Model: ObservableObject {
    static let modes = ["off", "silent", "medium", "high"]
    @Published var hosts: [Host] = [] { didSet { save() } }
    @Published var states: [UUID: JSON] = [:]
    @Published var notes: [UUID: String] = [:]
    @Published var pendingMode: [UUID: String] = [:]
    private var demoMode: [UUID: String] = [:]
    private var demoControl: [UUID: Bool] = [:]

    /// Automated tests launch the app with "-uitest": it starts with no PCs and saves nothing, so the
    /// real pairing on this iPhone is never touched by a test.
    static let uiTest = ProcessInfo.processInfo.arguments.contains("-uitest")

    init() {
        if Model.uiTest { return }
        if let d = UserDefaults.standard.data(forKey: "hosts"), let h = try? JSONDecoder().decode([Host].self, from: d) { hosts = h }
    }
    private func save() {
        if Model.uiTest { return }
        if let d = try? JSONEncoder().encode(hosts) { UserDefaults.standard.set(d, forKey: "hosts") }
    }

    /// A host can have several addresses (Tailscale first, then the home network): "a:8790,b:8790".
    private func bases(_ h: Host) -> [String] {
        h.address.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map { a in
            a.hasPrefix("http") ? a : "http://" + (a.contains(":") ? a : a + ":8790")
        }
    }

    private func call(_ h: Host, _ path: String, post: Bool = false) async -> (JSON?, String) {
        var last = "that address does not look right"
        for base in bases(h) {
            guard let url = URL(string: base + path) else { continue }
            var r = URLRequest(url: url)
            r.httpMethod = post ? "POST" : "GET"
            r.timeoutInterval = 4
            r.cachePolicy = .reloadIgnoringLocalCacheData
            r.setValue(h.token.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Remin-Token")
            do {
                let (data, resp) = try await URLSession.shared.data(for: r)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 { return (nil, "wrong pairing token") }
                guard code == 200, let j = (try? JSONSerialization.jsonObject(with: data)) as? JSON else {
                    return (nil, "the PC answered with code \(code)")
                }
                return (j, "")
            } catch {
                last = "cannot reach the PC - same Wi-Fi, or Tailscale on?"
            }
        }
        return (nil, last)
    }

    // ---- Vast account: read-only, straight from this iPhone to Vast ----
    @Published var vastMachines: [UUID: [JSON]] = [:]

    private func fetchVast(key: String) async -> ([JSON]?, String) {
        guard let url = URL(string: "https://console.vast.ai/api/v0/machines/") else { return (nil, "bad address") }
        var r = URLRequest(url: url)
        r.timeoutInterval = 12
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("Bearer " + key.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Authorization")
        do {
            let (data, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { return (nil, "Vast did not accept this API key") }
            guard code == 200, let any = try? JSONSerialization.jsonObject(with: data) else { return (nil, "Vast answered with code \(code)") }
            let list = ((any as? JSON)?["machines"] as? [Any]) ?? (any as? [Any]) ?? []
            return (list.compactMap { $0 as? JSON }, "")
        } catch {
            return (nil, "cannot reach Vast - check the internet connection")
        }
    }

    /// Checks the key with Vast and, if it works, saves it in the Keychain and adds the account.
    func addVast(name: String, key: String) async -> String {
        let (list, err) = await fetchVast(key: key)
        guard let list else { return err }
        let h = Host(name: name.isEmpty ? "Vast account" : name, address: "", token: "", vast: true)
        Keychain.set(key.trimmingCharacters(in: .whitespacesAndNewlines), for: h.id.uuidString)
        vastMachines[h.id] = list
        hosts.append(h)
        return ""
    }

    /// The user paired a PC on purpose (QR, link or by hand). If that PC is already listed (for example with an
    /// old pairing code) it is updated instead of added twice. PCs removed earlier may come back by themselves again.
    func adopt(_ h: Host) {
        ignoredPeers = []
        if let i = hosts.firstIndex(where: { !$0.demo && !$0.isVast && !parts($0.address).isDisjoint(with: parts(h.address)) }) {
            var old = hosts[i]
            old.address = h.address; old.token = h.token
            if old.name.isEmpty || old.name.contains(":") { old.name = h.name }
            hosts[i] = old
            notes[old.id] = ""
        } else {
            hosts.append(h)
        }
    }

    /// Tries a host before saving it. Returns "" when it answers.
    func test(_ h: Host) async -> String {
        if h.demo { return "" }
        let (j, err) = await call(h, "/api/state")
        if let j, j.s("agent") == "remin" { return "" }
        return err.isEmpty ? "that is not a Remin agent" : err
    }

    func refresh() async { for h in hosts { await refresh(h) } }

    func refresh(_ h: Host) async {
        if h.demo { states[h.id] = demoState(h); notes[h.id] = ""; return }
        if h.isVast {
            guard let key = Keychain.get(h.id.uuidString) else { notes[h.id] = "The API key is missing - remove this account and add it again."; return }
            let (list, err) = await fetchVast(key: key)
            if let list { vastMachines[h.id] = list; notes[h.id] = "" } else { notes[h.id] = err }
            return
        }
        let (j, err) = await call(h, "/api/state")
        if let j { states[h.id] = j; notes[h.id] = ""; await adoptPeers(of: h, j) } else { notes[h.id] = err }
    }

    // ---- one QR code for all: PCs with the same pairing code announce each other ----
    private var ignoredPeers: Set<String> {
        get { Model.uiTest ? [] : Set(UserDefaults.standard.stringArray(forKey: "ignoredPeers") ?? []) }
        set { if !Model.uiTest { UserDefaults.standard.set(Array(newValue), forKey: "ignoredPeers") } }
    }
    private func parts(_ address: String) -> Set<String> { Set(address.split(separator: ",").map(String.init)) }

    private func adoptPeers(of h: Host, _ st: JSON) async {
        for p in st.a("peers").compactMap({ $0 as? JSON }) {
            let address = p.s("address")
            if address.isEmpty || !ignoredPeers.isDisjoint(with: parts(address)) { continue }
            if let known = hosts.first(where: { !parts($0.address).isDisjoint(with: parts(address)) }) {
                if notes[known.id] == "wrong pairing token", let i = hosts.firstIndex(of: known) {   // listed with an old code: fix it
                    hosts[i].token = h.token; hosts[i].address = address; notes[known.id] = ""
                }
                continue
            }
            let peer = Host(name: p.s("name"), address: address, token: h.token)
            if await test(peer).isEmpty, !hosts.contains(where: { !parts($0.address).isDisjoint(with: parts(address)) }) {
                hosts.append(peer)
                await refresh(peer)
            }
        }
    }

    func setMode(_ h: Host, _ mode: String) async {
        pendingMode[h.id] = mode
        if h.demo {
            demoMode[h.id] = mode
            states[h.id] = demoState(h)
        } else {
            let (j, err) = await call(h, "/api/mode/" + mode, post: true)
            if let j { states[h.id] = j; notes[h.id] = "" } else { notes[h.id] = err + " - nothing changed" }
        }
        pendingMode[h.id] = nil
    }

    func setControl(_ h: Host, _ on: Bool) async {
        if h.demo {
            demoControl[h.id] = on
            states[h.id] = demoState(h)
            return
        }
        let (j, err) = await call(h, "/api/control/" + (on ? "on" : "off"), post: true)
        if let j { states[h.id] = j; notes[h.id] = "" } else { notes[h.id] = err + " - nothing changed" }
    }

    func remove(_ h: Host) {
        hosts.removeAll { $0.id == h.id }
        if h.isVast { Keychain.delete(h.id.uuidString) }
        else if !h.demo { ignoredPeers = ignoredPeers.union(parts(h.address)) }   // removed by hand: do not add it back by itself
        states[h.id] = nil; notes[h.id] = nil; vastMachines[h.id] = nil
    }

    // ---- demo host: sample machine, same rules as the real agent ----
    private static let targets: [String: (Double, Double)] = ["silent": (62, 0.65), "medium": (68, 0.80), "high": (74, 1.00)]

    private func demoState(_ h: Host) -> JSON {
        let mode = demoMode[h.id] ?? "off"
        let control = demoControl[h.id] ?? false
        let cards: [(String, Double, Double, Double)] = [("NVIDIA GeForce RTX 4090", 450, 150, 0.090), ("NVIDIA GeForce RTX 3090", 350, 100, 0.150)]
        var gpus: [JSON] = []
        for (i, c) in cards.enumerated() {
            var watts = 30.0, limit = c.1, temp = 38.0, note = control ? "mining off" : "off"
            if let t = Model.targets[mode] {
                let w = control ? max(c.1 * 0.45, min(c.1 * t.1, (t.0 - 24) / c.3)) : c.1
                limit = (w / 5).rounded() * 5
                watts = limit * 0.97
                temp = min(control ? t.0 : 90, 24 + watts * c.3)
                note = control ? "\(mode) - target \(Int(t.0)) C" : "off"
            }
            let fan = max(30, min(100, (temp - 40) * 2.6))
            gpus.append(["index": i, "name": c.0, "temp": temp.rounded(), "fan": fan.rounded(), "power": watts.rounded(),
                         "limit": limit, "min": c.2, "default": c.1, "max": c.1, "control": note])
        }
        var modes: JSON = [:]
        for (k, v) in Model.targets { modes[k] = ["temp": v.0, "cap": v.1] }
        return ["agent": "remin", "version": "demo", "activity": mode == "off" ? "idle" : "mining", "mode": mode,
                "control_enabled": control, "modes": modes, "gpus": gpus, "alerts": [String](), "log": [JSON]()]
    }
}
