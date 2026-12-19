// Remin Host - screens: terms, pairing, machines (GPUs + Mining mode with Off), settings.
import SwiftUI
import AVFoundation

@main
struct ReminHostApp: App {
    @StateObject private var model = Model()
    var body: some Scene {
        WindowGroup { RootView().modifier(PairingLink()).environmentObject(model).preferredColorScheme(.dark) }
    }
}

struct RootView: View {
    @EnvironmentObject var m: Model
    @AppStorage("termsAccepted") private var storedTerms = false
    // In an automated test the answer lives in memory only, so a test never changes the real setting.
    @State private var testTerms = ProcessInfo.processInfo.arguments.contains("-skipterms")
    private var termsAccepted: Bool { Model.uiTest ? testTerms : storedTerms }
    var body: some View {
        if !termsAccepted {
            TermsView(onAccept: { if Model.uiTest { testTerms = true } else { storedTerms = true } })
        } else if m.hosts.isEmpty {
            NavigationStack { AddHostView() }
        } else {
            TabView {
                NavigationStack { MachinesView() }.tabItem { Label("Machines", systemImage: "cpu") }
                NavigationStack { SettingsView() }.tabItem { Label("Settings", systemImage: "gearshape") }
            }.tint(Pal.blue)
        }
    }
}

/// Opening a remin://pair?... link (from Messages, Mail, Notes or the Camera) pairs the PC directly.
struct PairingLink: ViewModifier {
    @EnvironmentObject var m: Model
    @State private var message = ""
    @State private var showing = false
    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                guard let p = parsePairing(url.absoluteString) else { return }
                let h = Host(name: p.name, address: p.address, token: p.token)
                Task {
                    let err = await m.test(h)
                    if err.isEmpty { m.adopt(h); message = "Connected. Remin is watching only until you turn control on." }
                    else { message = "Could not connect: " + err }
                    showing = true
                }
            }
            .alert("Remin", isPresented: $showing) { Button("OK") {} } message: { Text(message) }
    }
}

struct Card<Content: View>: View {
    var fill: Color = Pal.card
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct WideButton: View {
    let title: String
    var fill: Color = .white
    var text: Color = .black
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.bold)).foregroundStyle(text)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(fill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }.buttonStyle(.plain)
    }
}

// ---------- first run: honest terms ----------
enum Terms {
    static let points: [(String, String)] = [
        ("What Remin does", "Shows your Vast.ai machines: rented, mining or idle, temperatures, fans and power. If you switch control on, it also sets the mining power of your GPUs from their temperature."),
        ("Control starts off", "After install Remin only watches. Nothing on your PC changes until you turn control on, and you see the exact watts first."),
        ("Rented always wins", "A machine with a client always runs at the card's full default power. Remin never slows a client down."),
        ("Your keys stay with you", "Remin has no server of its own. If you add your Vast API key, it is stored only in this iPhone's Keychain and sent only to Vast, to read your machines. The agent on your PC never needs it."),
        ("At your own risk", "Remin is free software with no warranty of any kind. You are responsible for your hardware, your electricity and your Vast listings."),
    ]
}

struct TermsView: View {
    let onAccept: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Before you start").font(.largeTitle.weight(.bold)).padding(.top, 24)
                ForEach(Terms.points, id: \.0) { p in
                    Card {
                        Text(p.0).font(.headline)
                        Text(p.1).font(.subheadline).foregroundStyle(Pal.mu)
                    }
                }
                WideButton(title: "I understand", fill: Pal.blue, text: .white, action: onAccept).padding(.top, 6)
            }.padding(.horizontal, 14).padding(.bottom, 30)
        }.background(Pal.bg.ignoresSafeArea())
    }
}

// ---------- pairing ----------
/// A pairing link looks like  remin://pair?h=100.64.0.10:8790,192.168.0.20:8790&t=TOKEN
/// (printed, and shown as a QR code, by the agent). Opening the link on the iPhone also works.
func parsePairing(_ text: String) -> (address: String, token: String, name: String)? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard t.hasPrefix("remin://pair?") else { return nil }
    var address = "", token = "", name = ""
    for pair in t.dropFirst("remin://pair?".count).split(separator: "&") {
        let kv = pair.split(separator: "=", maxSplits: 1)
        guard kv.count == 2 else { continue }
        let value = String(kv[1]).removingPercentEncoding ?? String(kv[1])
        if kv[0] == "h" { address = value }
        if kv[0] == "t" { token = value }
        if kv[0] == "n" { name = value }
    }
    return address.isEmpty || token.isEmpty ? nil : (address, token, name)
}

struct AddHostView: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var token = ""
    @State private var note = ""
    @State private var busy = false
    @State private var scanning = false
    @State private var byHand = false
    @State private var vastKey = ""
    @State private var vastNote = ""
    @State private var vastBusy = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Card {
                    Text("Connect your host PC").font(.headline)
                    Text("On the PC, run:  python3 remin_agent.py --pair\nIt shows a QR code and a link. Scan the code, or open the link on this iPhone.\nMore PCs with the same pairing code on your home network appear by themselves.")
                        .font(.caption).foregroundStyle(Pal.mu)
                    WideButton(title: busy ? "Connecting…" : "Scan the code", fill: Pal.blue, text: .white) { scanning = true }
                    WideButton(title: "Paste pairing code", fill: Pal.card2, text: .white) {
                        use(UIPasteboard.general.string ?? "", from: "The clipboard has no pairing code.")
                    }
                    if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Pal.red) }
                    DisclosureGroup("Type it by hand", isExpanded: $byHand) {
                        VStack(spacing: 8) {
                            field("Address (for example: 100.64.0.10)", $address)
                            field("Pairing token", $token)
                            WideButton(title: "Connect") { connect() }
                        }.padding(.top, 6)
                    }.font(.subheadline).tint(.white)
                    field("Name, optional (for example: Garage rig)", $name)
                }
                Card {
                    Text("Only want to see your machines and earnings?").font(.headline)
                    Text("Add your Vast API key. Nothing to install on the PC, works anywhere. Remin only reads. The key stays in this iPhone's Keychain and goes only to Vast. Use a read-only key if you have one.")
                        .font(.caption).foregroundStyle(Pal.mu)
                    SecureField("Vast API key", text: $vastKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(11).background(Pal.card2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    if !vastNote.isEmpty { Text(vastNote).font(.caption).foregroundStyle(Pal.red) }
                    WideButton(title: vastBusy ? "Checking…" : "Connect Vast account") { connectVast() }
                }
                Card {
                    Text("No PC ready yet?").font(.headline)
                    Text("The demo shows a sample machine with two GPUs. Nothing real is touched.").font(.caption).foregroundStyle(Pal.mu)
                    WideButton(title: "Try the demo") {
                        m.hosts.append(Host(name: "Demo rig", address: "", token: "", demo: true)); dismiss()
                    }
                }
            }.padding(.horizontal, 14).padding(.vertical, 16)
        }
        .background(Pal.bg.ignoresSafeArea())
        .navigationTitle("Add a PC").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $scanning) {
            ZStack(alignment: .bottom) {
                QRScanner { code in scanning = false; use(code, from: "That is not a Remin pairing code.") }
                    .ignoresSafeArea()
                Text("Point the camera at the code on your PC").font(.subheadline.weight(.semibold))
                    .padding(12).background(Color.black.opacity(0.6), in: Capsule()).padding(.bottom, 30)
            }
        }
    }
    private func field(_ label: String, _ text: Binding<String>) -> some View {
        TextField(label, text: text)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(11).background(Pal.card2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    private func connectVast() {
        guard !vastBusy else { return }
        if vastKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { vastNote = "Paste your Vast API key first."; return }
        vastBusy = true; vastNote = ""
        Task {
            let err = await m.addVast(name: name, key: vastKey)
            vastBusy = false
            if err.isEmpty { vastKey = ""; dismiss() } else { vastNote = "Could not connect: " + err }
        }
    }
    private func use(_ code: String, from failure: String) {
        guard let p = parsePairing(code) else { note = failure; return }
        address = p.address; token = p.token
        if name.isEmpty { name = p.name }
        connect()
    }
    private func connect() {
        guard !busy else { return }
        if address.trimmingCharacters(in: .whitespaces).isEmpty { note = "Scan the code, or type the PC's address."; return }
        let h = Host(name: name, address: address, token: token)
        busy = true; note = ""
        Task {
            let err = await m.test(h)
            busy = false
            if err.isEmpty { m.adopt(h); dismiss() } else { note = "Could not connect: " + err }
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC(); vc.onCode = onCode; return vc
    }
    func updateUIViewController(_ vc: ScannerVC, context: Context) {}
}

final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var done = false
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning { session.stopRunning() }
    }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !done, let o = objects.first as? AVMetadataMachineReadableCodeObject, let text = o.stringValue else { return }
        done = true
        onCode?(text)
    }
}

// ---------- machines ----------
struct MachinesView: View {
    @EnvironmentObject var m: Model
    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                MissingPCsCard()
                ForEach(m.hosts) { h in
                    if h.isVast { VastSection(host: h) } else { HostSection(host: h) }
                }
            }.padding(.horizontal, 14).padding(.bottom, 24)
        }
        .background(Pal.bg.ignoresSafeArea())
        .navigationTitle("Remin")
        .refreshable { await m.refresh() }
        .task {
            while !Task.isCancelled {
                await m.refresh()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}

struct HostSection: View {
    @EnvironmentObject var m: Model
    let host: Host
    var body: some View {
        let st = m.states[host.id] ?? [:]
        let note = m.notes[host.id] ?? ""
        let gpus = st.a("gpus").compactMap { $0 as? JSON }
        let alerts = st.a("alerts").compactMap { $0 as? String }
        VStack(spacing: 10) {
            HStack {
                Text(title(st)).font(.title3.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                if host.demo { Text("DEMO").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2).background(Pal.card2, in: Capsule()) }
                Spacer()
                ActivityTag(activity: st.s("activity"))
            }
            if !note.isEmpty {
                Card(fill: Pal.card) { Text(note).font(.subheadline).foregroundStyle(Pal.red) }
            }
            ForEach(alerts, id: \.self) { a in
                Card(fill: Color(red: 0.23, green: 0.08, blue: 0.09)) { Text(a).font(.subheadline.weight(.semibold)).foregroundStyle(Pal.red) }
            }
            if !gpus.isEmpty {
                Card { ForEach(Array(gpus.enumerated()), id: \.offset) { item in GPURow(g: item.element) } }
                ModeCard(host: host, st: st, gpus: gpus)
            } else if note.isEmpty {
                Card { Text("Waiting for the first reading…").font(.subheadline).foregroundStyle(Pal.mu) }
            }
        }
    }
}

extension HostSection {
    /// The name the user typed, else the PC's own hostname - never the raw address list.
    func title(_ st: JSON) -> String {
        if !host.name.isEmpty && !host.name.contains(":") { return host.name }
        let pc = st.s("hostname")
        return pc.isEmpty ? "Host PC" : pc
    }
}

struct ActivityTag: View {
    let activity: String
    var body: some View {
        let grey = activity == "unlisted" || activity == "unknown"
        let color: Color = activity == "rented" ? Pal.blue : (activity == "mining" ? Pal.yellow : (grey ? Pal.card2 : Pal.red))
        Text(activity.isEmpty ? "—" : activity.uppercased()).font(.caption.weight(.bold))
            .foregroundStyle(activity == "mining" ? Color.black : Color.white)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(activity.isEmpty ? Pal.card2 : color, in: Capsule())
    }
}

struct GPURow: View {
    let g: JSON
    var body: some View {
        let name = g.s("name").replacingOccurrences(of: "NVIDIA GeForce ", with: "")
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.subheadline.weight(.bold))
                Spacer()
                Text(g.n("temp").map { "\(Int($0)) °C" } ?? "— °C").font(.title3.weight(.bold)).monospacedDigit()
                    .foregroundStyle((g.n("temp") ?? 0) >= 80 ? Pal.red : Color.white)
            }
            Text(detail).font(.caption).foregroundStyle(Pal.mu).monospacedDigit()
        }.padding(.vertical, 2)
    }
    private var detail: String {
        let fan = g.n("fan").map { "fan \(Int($0))%" } ?? "fan —"
        let power = g.n("power").map { "\(Int($0)) W" } ?? "— W"
        let limit = g.n("limit").map { "limit \(Int($0)) W" } ?? "limit —"
        return fan + " · " + power + " · " + limit
    }
}

/// Machines that are on the Vast account but have no connected PC: the agent is not installed there yet.
struct MissingPCsCard: View {
    @EnvironmentObject var m: Model
    var body: some View {
        let connected = Set(m.hosts.filter { !$0.isVast && !$0.demo }.compactMap { m.states[$0.id]?.s("hostname").lowercased() }.filter { !$0.isEmpty })
        let onVast = m.hosts.filter { $0.isVast }.flatMap { m.vastMachines[$0.id] ?? [] }
        let missing = onVast.filter { !$0.s("hostname").isEmpty && !connected.contains($0.s("hostname").lowercased()) }
        if !missing.isEmpty {
            Card(fill: Pal.card2) {
                Text(missing.count == 1 ? "1 machine has no PC connected" : "\(missing.count) machines have no PC connected").font(.headline)
                ForEach(Array(missing.enumerated()), id: \.offset) { item in
                    let mc = item.element
                    let count = Int(mc.n("num_gpus") ?? 0)
                    Text("\(mc.s("hostname")) · " + (count > 1 ? "\(count)× " : "") + mc.s("gpu_name")).font(.subheadline)
                }
                Text("You see their rentals and earnings from Vast. Install the Remin agent on the PC to also see temperatures and use mining modes.")
                    .font(.caption).foregroundStyle(Pal.mu)
            }
        }
    }
}

// ---------- Vast account: machines, rentals and earnings, read-only ----------
struct VastSection: View {
    @EnvironmentObject var m: Model
    let host: Host
    var body: some View {
        let list = m.vastMachines[host.id] ?? []
        let note = m.notes[host.id] ?? ""
        VStack(spacing: 10) {
            HStack {
                Text(host.name).font(.title3.weight(.bold))
                Text("VAST").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2).background(Pal.card2, in: Capsule())
                Spacer()
            }
            if !note.isEmpty { Card { Text(note).font(.subheadline).foregroundStyle(Pal.red) } }
            ForEach(Array(list.enumerated()), id: \.offset) { item in VastMachineCard(mc: item.element) }
            if list.isEmpty && note.isEmpty {
                Card { Text("No machines on this account yet.").font(.subheadline).foregroundStyle(Pal.mu) }
            }
        }
    }
}

struct VastMachineCard: View {
    let mc: JSON
    var body: some View {
        let rented = (mc.n("current_rentals_running") ?? 0) > 0
        let listed = (mc["listed"] as? Bool) ?? true
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                ActivityTag(activity: rented ? "rented" : (listed ? "free" : "unlisted"))
            }
            ForEach(rows, id: \.0) { r in
                HStack {
                    Text(r.0).font(.subheadline).foregroundStyle(Pal.mu)
                    Spacer()
                    Text(r.1).font(.subheadline.weight(.semibold)).monospacedDigit()
                }
            }
        }
    }
    private var title: String {
        let gpu = mc.s("gpu_name")
        let count = Int(mc.n("num_gpus") ?? 0)
        let id = mc.n("id").map { "#\(Int($0))" } ?? "Machine"
        if gpu.isEmpty { return id }
        return (count > 1 ? "\(count)× " : "") + gpu + "  " + id
    }
    /// Only the values Vast actually sent. Money is in US dollars, as on Vast.
    private var rows: [(String, String)] {
        var out: [(String, String)] = []
        if let p = mc.n("listed_gpu_cost") { out.append(("Your price per GPU", "$" + String(format: "%.3f", p) + "/h")) }
        if let b = mc.n("min_bid_price") { out.append(("Interruptible minimum", "$" + String(format: "%.3f", b) + "/h")) }
        if let r = mc.n("current_rentals_running") { out.append(("Rentals running", "\(Int(r))")) }
        if let e = mc.n("earn_day") { out.append(("Earned yesterday", "$" + String(format: "%.2f", e))) }
        if let e = mc.n("earn_hour") { out.append(("Earning now", "$" + String(format: "%.3f", e) + "/h")) }
        if let r = mc.n("reliability2") { out.append(("Reliability", String(format: "%.1f", r * 100) + "%")) }
        if let end = mc.n("end_date") {
            let f = DateFormatter(); f.dateStyle = .medium
            out.append(("Offer ends", f.string(from: Date(timeIntervalSince1970: end))))
        }
        return out
    }
}

// ---------- Mining mode: Off | Silent | Medium | High ----------
struct ModeCard: View {
    @EnvironmentObject var m: Model
    let host: Host
    let st: JSON
    let gpus: [JSON]
    @State private var askControl = false
    private let labels = ["off": "Off", "silent": "Silent", "medium": "Medium", "high": "High"]

    var body: some View {
        let control = st.b("control_enabled")
        let mode = m.pendingMode[host.id] ?? st.s("mode")
        let unknown = st.s("activity") == "unknown"
        let rented = st.s("activity") == "rented" || unknown      // unknown is treated like rented: hands off
        let fill: Color = !control ? Pal.orange : (rented ? Pal.card : Pal.level(mode))
        Card(fill: fill) {
            HStack {
                Text("Mining mode").font(.headline)
                Spacer()
                Text(tag(control: control, rented: rented, mode: mode)).font(.caption.weight(.bold))
            }
            if !control {
                Text("Remin is not changing anything on this PC yet.").font(.caption)
                WideButton(title: "Turn control on") { askControl = true }
                Text("You will see the exact watts before anything is applied.").font(.caption2)
            } else {
                Text(line(rented: rented, mode: mode)).font(.caption).monospacedDigit()
                HStack(spacing: 6) {
                    ForEach(Model.modes, id: \.self) { k in
                        Button { Task { await m.setMode(host, k) } } label: {
                            Text(labels[k] ?? k).font(.caption.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .foregroundStyle(mode == k ? Color.black : Color.white)
                                .background(mode == k ? Color.white : Color.black.opacity(0.26),
                                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }.buttonStyle(.plain)
                    }
                }
                Text(foot(rented: rented, mode: mode)).font(.caption2)
            }
        }
        .foregroundStyle(.white)
        .confirmationDialog("Turn control on for \(host.name.isEmpty || host.name.contains(":") ? "this PC" : host.name)?", isPresented: $askControl, titleVisibility: .visible) {
            Button("Turn control on") { Task { await m.setControl(host, true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(limitsText)
        }
    }

    private var limitsText: String {
        var lines = ["While mining, Remin will set each GPU's power limit from its temperature:"]
        for g in gpus {
            let name = g.s("name").replacingOccurrences(of: "NVIDIA GeForce ", with: "")
            if let d = g.n("default") {
                let lo = max(g.n("min") ?? 0, d * 0.45)
                lines.append("\(name): between \(Int(lo)) W and \(Int(d)) W")
            } else {
                lines.append("\(name): watch only (no readings)")
            }
        }
        lines.append("Rented: always full power. Mining starts in Off.")
        return lines.joined(separator: "\n")
    }

    private func tag(control: Bool, rented: Bool, mode: String) -> String {
        if !control { return "WATCHING ONLY" }
        if st.s("activity") == "unknown" { return "NOT CHANGING" }
        if rented { return "RENTED" }
        return mode == "off" ? "MINING OFF" : "MINING"
    }

    private func line(rented: Bool, mode: String) -> String {
        if st.s("activity") == "unknown" { return "Remin cannot see if this PC is rented, so it changes nothing." }
        if rented { return "Full power for the client." }
        if mode == "off" { return "Waiting for a client. Cool and quiet." }
        let target = st.d("modes").d(mode).n("temp").map { "Target \(Int($0)) °C" } ?? "Target —"
        let hottest = gpus.compactMap { $0.n("temp") }.max().map { " · now \(Int($0)) °C" } ?? ""
        let watts = gpus.compactMap { $0.n("limit") }.reduce(0, +)
        return target + hottest + " · \(Int(watts)) W"
    }

    private func foot(rented: Bool, mode: String) -> String {
        if rented { return "\(labels[mode] ?? mode) applies again when the machine is free." }
        if mode == "off" { return "Earns nothing while free. Rentals are not affected." }
        return "Each GPU finds its own level from the temperature."
    }
}

// ---------- settings ----------
struct SettingsView: View {
    @EnvironmentObject var m: Model
    var body: some View {
        List {
            Section("Your PCs") {
                ForEach(m.hosts) { h in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.name.isEmpty || h.name.contains(":") ? ((m.states[h.id] ?? [:]).s("hostname").isEmpty ? "Host PC" : (m.states[h.id] ?? [:]).s("hostname")) : h.name)
                        Text(h.demo ? "Demo" : (h.isVast ? "Vast account (read-only)" : h.address)).font(.caption).foregroundStyle(Pal.mu)
                    }
                    .swipeActions { Button("Remove", role: .destructive) { m.remove(h) } }
                }
                NavigationLink("Add a PC") { AddHostView() }
            }
            Section("Control") {
                ForEach(m.hosts) { h in
                    if (m.states[h.id] ?? [:]).b("control_enabled") {
                        Button("Turn control off on \(h.name.isEmpty ? "this PC" : h.name)", role: .destructive) { Task { await m.setControl(h, false) } }
                    }
                }
                Text("With control off, Remin only watches.").font(.caption).foregroundStyle(Pal.mu)
            }
            Section("How Remin works") {
                ForEach(Terms.points, id: \.0) { p in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.0).font(.subheadline.weight(.semibold))
                        Text(p.1).font(.caption).foregroundStyle(Pal.mu)
                    }
                }
            }
        }
        .navigationTitle("Settings")
    }
}
