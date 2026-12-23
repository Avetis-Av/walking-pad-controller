import ActivityKit
import SwiftUI
import CoreBluetooth

@main
struct WalkingPadApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

// Talks to the treadmill over the standard Bluetooth Fitness Machine Service (FTMS).
final class Treadmill: NSObject, ObservableObject {
    static let ftms = CBUUID(string: "1826")
    static let dataID = CBUUID(string: "2ACD")
    static let rangeID = CBUUID(string: "2AD4")
    static let controlID = CBUUID(string: "2AD9")
    static let kmPerMile = 1.609344
    static let capKmh = 4.0 * kmPerMile   // Never ask for more than 4 mph.

    @Published var details: [String] = []
    @Published var status = "Starting Bluetooth…"
    @Published var warning: String?
    @Published var found: [CBPeripheral] = []
    @Published var ready = false
    @Published var kmh: Double?           // Speed reported by the treadmill.
    @Published var target: Double?        // Speed last asked for, in km/h.

    private var central: CBCentralManager!
    private var device: CBPeripheral?
    private var control: CBCharacteristic?
    private var minKmh = 1.0, maxKmh = 6.0, stepKmh = 0.1
    private var queue: [[UInt8]] = []
    private var waitingFor: UInt8?
    private var ticket = 0
    private var stopRetried = false
    private var writeType: CBCharacteristicWriteType = .withResponse
    private var lastBytes: [UInt8] = []
    private var sendError: String?
    private var island: Activity<PadActivity>?
    private var islandAt = Date.distantPast
    private var islandMph = 0.0
    private var movingSince: Date?
    private var startTry = 0              // 0 when no start is in progress.

    var moving: Bool { (kmh ?? 0) > 0 }

    override init() {
        super.init()
        // Clear anything left over from a session that ended while the app was closed.
        let old = Activity<PadActivity>.activities
        Task { for a in old { await a.end(nil, dismissalPolicy: .immediate) } }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: Dynamic Island and Lock Screen

    private func updateIsland() {
        guard let kmh, kmh > 0 else {
            movingSince = nil
            guard let a = island else { return }
            island = nil
            Task { @MainActor in await a.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let began = movingSince ?? Date()
        movingSince = began
        let mph = kmh / Self.kmPerMile
        // Refresh on a new speed, and often enough that iOS doesn't mark it as out of date.
        guard island == nil || mph != islandMph || Date().timeIntervalSince(islandAt) > 8 else { return }
        let content = ActivityContent(state: PadActivity.ContentState(mph: mph, startedAt: began),
                                      staleDate: Date().addingTimeInterval(20))
        if let a = island {
            Task { @MainActor in await a.update(content) }
        } else {
            // iOS only allows this while the app is open on screen.
            guard UIApplication.shared.applicationState == .active else { return }
            do { island = try Activity.request(attributes: PadActivity(), content: content) }
            catch { note("Dynamic Island: \(error.localizedDescription)"); islandAt = Date(); return }
        }
        islandMph = mph
        islandAt = Date()
    }

    private func islandLost() {
        guard let a = island else { return }
        let state = PadActivity.ContentState(mph: 0, startedAt: movingSince ?? Date(), lost: true)
        Task { @MainActor in await a.update(ActivityContent(state: state, staleDate: nil)) }
        islandAt = .distantPast
    }

    // MARK: Buttons

    func start() {
        guard startTry == 0 else { return }
        warning = nil
        startTry = 1
        send([0x00])
        send([0x07])
    }

    // Some treadmills want a reset, or a speed, before they accept Start.
    private func startRefused(_ code: UInt8) {
        guard !moving else { startTry = 0; return }
        startTry += 1
        switch startTry {
        case 2:
            [[0x01], [0x00], [0x07]].forEach { queue.append($0) }
        case 3:
            let n = UInt16((minKmh * 100).rounded())
            [[0x00], [0x02, UInt8(n & 0xFF), UInt8(n >> 8)], [0x07]].forEach { queue.append($0) }
        default:
            startTry = 0
            warning = code == 255
                ? "Couldn't send Start: \(sendError ?? "unknown Bluetooth error")"
                : "The treadmill refused to start (code \(code)). Check that the bar is down and the panel doesn't show E07."
        }
    }

    func note(_ text: String) {
        print("PAD", text)
        details.append("\(Date().formatted(date: .omitted, time: .standard))  \(text)")
        if details.count > 200 { details.removeFirst() }
    }

    private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

    func stop() {
        startTry = 0
        stopRetried = false
        sendStop()
    }

    func change(byMph mph: Double) {
        let top = min(maxKmh, Self.capKmh)
        let wanted = (target ?? kmh ?? minKmh) + mph * Self.kmPerMile
        let clamped = max(minKmh, min(top, wanted))
        var value = minKmh + ((clamped - minKmh) / stepKmh).rounded() * stepKmh
        if value > top + 0.0001 { value -= stepKmh }
        target = value
        let n = UInt16((value * 100).rounded())
        queue.removeAll { $0.first == 0x02 }   // Only the newest speed matters.
        send([0x02, UInt8(n & 0xFF), UInt8(n >> 8)])
    }

    func connect(_ p: CBPeripheral) {
        central.stopScan()
        warning = nil
        device = p
        p.delegate = self
        status = "Connecting…"
        central.connect(p)
    }

    func forget() {
        UserDefaults.standard.removeObject(forKey: "treadmill")
        if let d = device { central.cancelPeripheralConnection(d) }
        reset()
        scan()
    }

    // MARK: Commands, one at a time. Stop skips the queue.

    private func sendStop() {
        queue.removeAll()
        target = nil
        waitingFor = nil
        write([0x08, 0x01])
    }

    private func send(_ bytes: [UInt8]) {
        queue.append(bytes)
        next()
    }

    private func next() {
        guard waitingFor == nil, !queue.isEmpty else { return }
        write(queue.removeFirst())
    }

    private func write(_ bytes: [UInt8]) {
        guard let d = device, let c = control, d.state == .connected else {
            if bytes[0] == 0x08 { stopFailed() }
            return
        }
        ticket += 1
        let mine = ticket
        waitingFor = bytes[0]
        lastBytes = bytes
        sendError = nil
        note("Sent \(hex(bytes)) \(writeType == .withResponse ? "with" : "without") response")
        d.writeValue(Data(bytes), for: c, type: writeType)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.ticket == mine, self.waitingFor == bytes[0] else { return }
            self.finished(bytes[0], result: self.sendError == nil ? nil : 255)
        }
    }

    private func finished(_ op: UInt8, result: UInt8?) {
        guard waitingFor == op else { return }
        waitingFor = nil
        if result == nil { note("No reply") }
        if op == 0x07, startTry > 0 {
            if let r = result, r != 1 { startRefused(r) } else { startTry = 0 }
        } else if op == 0x08 {
            if result == 1 {
                warning = nil
            } else if kmh != 0 {
                if stopRetried { stopFailed() } else { stopRetried = true; sendStop() }
            }
        } else if let r = result, r != 1 {
            if op == 0x02 { target = nil }
            if op == 0x02, startTry == 0 { warning = "The treadmill refused that speed (code \(r))." }
        }
        next()
    }

    private func stopFailed() {
        warning = "Stop may not have worked. Step off and switch the treadmill off at the power."
    }

    // MARK: Finding and losing the treadmill

    private func scan() {
        guard central.state == .poweredOn else { return }
        status = "Looking for the treadmill…"
        found = []
        if let saved = UserDefaults.standard.string(forKey: "treadmill"), let id = UUID(uuidString: saved),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(p)
            return
        }
        // Also finds a treadmill that iPhone Settings is already connected to.
        found = central.retrieveConnectedPeripherals(withServices: [Self.ftms])
        central.scanForPeripherals(withServices: nil)
    }

    private func reset() {
        control = nil; device = nil; ready = false; kmh = nil; target = nil
        queue = []; waitingFor = nil; startTry = 0
    }
}

extension Treadmill: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: scan()
        case .unauthorized: reset(); status = "Allow Bluetooth for this app in iPhone Settings."
        case .poweredOff: reset(); status = "Turn on Bluetooth."
        default: reset(); status = "Bluetooth isn't available."
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData ad: [String: Any], rssi: NSNumber) {
        let services = ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        guard services.contains(Self.ftms) || name.localizedCaseInsensitiveContains("treadmill") else { return }
        if !found.contains(where: { $0.identifier == p.identifier }) { found.append(p) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        reset()
        warning = "Couldn't connect. Close other treadmill apps and try again."
        scan()
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard device?.identifier == p.identifier else { return }
        let wasMoving = moving
        if wasMoving { islandLost() }
        reset()
        if wasMoving { warning = "Connection lost. The belt may still be moving. Step off and switch it off at the power." }
        scan()
    }
}

extension Treadmill: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.ftms }) else {
            let list = (p.services ?? []).map { $0.uuid.uuidString }.joined(separator: ", ")
            warning = "This device doesn't use the standard treadmill protocol. Services: \(list.isEmpty ? "none" : list)"
            forget()
            return
        }
        note("Services: " + (p.services ?? []).map { $0.uuid.uuidString }.joined(separator: ", "))
        p.discoverCharacteristics(nil, for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        note("Features: " + (s.characteristics ?? []).map { $0.uuid.uuidString }.joined(separator: ", "))
        for c in s.characteristics ?? [] {
            switch c.uuid {
            case Self.dataID: p.setNotifyValue(true, for: c)
            case Self.rangeID, CBUUID(string: "2ACC"): p.readValue(for: c)
            case CBUUID(string: "2ADA"), CBUUID(string: "2AD3"): p.setNotifyValue(true, for: c)
            case Self.controlID:
                control = c
                writeType = c.properties.contains(.write) ? .withResponse : .withoutResponse
                note("Control properties \(c.properties.rawValue)")
                p.setNotifyValue(true, for: c)
            default: break
            }
        }
        guard control != nil else {
            warning = "This treadmill shares its speed but doesn't accept commands."
            return
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == Self.controlID else { return }
        if let error { warning = "Couldn't take control: \(error.localizedDescription)"; return }
        ready = true
        status = "Connected to \(p.name ?? "treadmill")"
        UserDefaults.standard.set(p.identifier.uuidString, forKey: "treadmill")
        send([0x00])
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard let error, c.uuid == Self.controlID, waitingFor != nil else { return }
        note("Send failed: \(error)")
        if writeType == .withResponse, c.properties.contains(.writeWithoutResponse) {
            writeType = .withoutResponse
            write(lastBytes)
        } else {
            // Some treadmills report an error but still answer, so wait for the timeout.
            sendError = error.localizedDescription
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let d = c.value.map({ [UInt8]($0) }) else { return }
        func u16(_ i: Int) -> Double { Double(UInt16(d[i]) | UInt16(d[i + 1]) << 8) / 100 }
        if c.uuid != Self.dataID { note("\(c.uuid.uuidString) says \(hex(d))") }
        switch c.uuid {
        case Self.dataID where d.count >= 4 && d[0] & 1 == 0:
            let old = kmh
            kmh = u16(2)
            if old != kmh { note("Speed \(u16(2)) km/h") }
            if moving && old == 0 { warning = nil }
            if kmh == 0 { target = nil }
            updateIsland()
        case Self.rangeID where d.count >= 6 && u16(2) > u16(0):
            minKmh = max(u16(0), 0.1); maxKmh = u16(2); stepKmh = max(u16(4), 0.01)
        case Self.controlID where d.count >= 3 && d[0] == 0x80:
            finished(d[1], result: d[2])
        default: break
        }
    }
}

struct ContentView: View {
    @StateObject private var pad = Treadmill()
    @State private var showDetails = false

    private func mph(_ k: Double?) -> String {
        k.map { String(format: "%.1f", $0 / Treadmill.kmPerMile) } ?? "–"
    }

    var body: some View {
        VStack(spacing: 20) {
            Text(pad.status).foregroundStyle(.secondary)
            if let w = pad.warning {
                Text(w).bold().foregroundStyle(.white).padding().frame(maxWidth: .infinity)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 12))
            }
            if pad.ready { controls } else { picker }
            Button("Details") { showDetails = true }.font(.footnote)
        }
        .padding()
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showDetails) {
            ScrollView {
                Text(pad.details.joined(separator: "\n")).font(.footnote.monospaced())
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }

    private var picker: some View {
        VStack(spacing: 12) {
            Spacer()
            ForEach(pad.found, id: \.identifier) { p in
                Button { pad.connect(p) } label: {
                    Text(p.name ?? "Unnamed treadmill").font(.title2.bold()).frame(maxWidth: .infinity, minHeight: 64)
                }
                .buttonStyle(.borderedProminent)
            }
            if pad.found.isEmpty { ProgressView() }
            Spacer()
        }
    }

    private var controls: some View {
        VStack(spacing: 20) {
            Spacer()
            Text(mph(pad.kmh)).font(.system(size: 84, weight: .bold)).monospacedDigit()
            Text(pad.target == nil ? "mph" : "mph, going to \(mph(pad.target))").foregroundStyle(.secondary)
            HStack(spacing: 16) {
                speedButton("minus", "Slower", -0.2)
                speedButton("plus", "Faster", 0.2)
            }
            .disabled(pad.kmh == 0)
            Spacer()
            Button { pad.start() } label: {
                Text("Start").font(.title.bold()).frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.borderedProminent).tint(.green).disabled(pad.moving)
            Button { pad.stop() } label: {
                Text("STOP").font(.largeTitle.bold()).frame(maxWidth: .infinity, minHeight: 84)
            }
            .buttonStyle(.borderedProminent).tint(.red)
            Button("Use a different treadmill") { pad.forget() }.font(.footnote).disabled(pad.moving)
        }
    }

    private func speedButton(_ icon: String, _ label: String, _ by: Double) -> some View {
        Button { pad.change(byMph: by) } label: {
            Image(systemName: icon).font(.largeTitle.bold()).frame(maxWidth: .infinity, minHeight: 64)
        }
        .buttonStyle(.bordered).accessibilityLabel(label)
    }
}
