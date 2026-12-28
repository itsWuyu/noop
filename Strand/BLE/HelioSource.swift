import Foundation
import Combine
import CoreBluetooth
import Security
import StrandAnalytics
import WhoopProtocol
import WhoopStore
import ZeppProtocol
#if os(iOS)
import UIKit
#endif

// MARK: - Auth key

/// The strap's 16-byte auth key, per registry device id, in the Keychain. The key is a credential: it is
/// never logged, never leaves this device (`ThisDeviceOnly` keeps it out of backups and iCloud Keychain),
/// and is readable while the phone is locked so a background reconnect can authenticate.
enum HelioKeyStore {
    private static let service = "com.noop.helio.authkey"

    /// The key as 32 lower-case hex digits, or nil. Accepts whitespace and colons anywhere and one leading
    /// `0x`; anything else is rejected, because a wrong key must be a visible error.
    static func normalized(_ text: String) -> String? {
        var body = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if body.hasPrefix("0x") || body.hasPrefix("0X") { body = body.dropFirst(2) }
        let digits = body.filter { !$0.isWhitespace && $0 != ":" }
        guard digits.count == 32, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return digits.lowercased()
    }

    private static func baseQuery(_ deviceId: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: deviceId]
    }

    @discardableResult
    static func save(hex: String, deviceId: String) -> Bool {
        guard let hex = normalized(hex) else { return false }
        SecItemDelete(baseQuery(deviceId) as CFDictionary)
        var attrs = baseQuery(deviceId)
        attrs[kSecValueData as String] = Data(hex.utf8)
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func read(deviceId: String) -> ZeppAuthKey? {
        var query = baseQuery(deviceId)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let hex = String(data: data, encoding: .utf8) else { return nil }
        return ZeppAuthKey(hex: hex)
    }

    static func hasKey(deviceId: String) -> Bool { read(deviceId: deviceId) != nil }

    static func clear(deviceId: String) { SecItemDelete(baseQuery(deviceId) as CFDictionary) }

    /// Only the Helio Strap speaks the authenticated history protocol here; other Huami bands stay on
    /// `HuamiHRSource`.
    static func isHelioStrap(_ device: PairedDevice) -> Bool {
        device.sourceKind == .huami && device.model.range(of: "Helio Strap", options: .caseInsensitive) != nil
    }
}

// MARK: - Mapping

/// Strap records → NOOP's own rows. Pure, so the rules are unit-tested without a strap.
enum HelioMapper {
    struct Output {
        var streams = Streams()
        var nights: [CachedSleepSession] = []
    }

    /// - Parameters:
    ///   - since: start of the fetched window. A night that began before it is only partly covered, so it is
    ///     not emitted (its HRV mean would be computed from half a night); an earlier sync banked it whole.
    ///   - lastStep: the newest stored step row. The strap reports steps PER MINUTE while NOOP stores a
    ///     running u16 counter, so new rows continue from there and already-stored minutes are skipped.
    static func map(_ rounds: [ZeppParsedRecords], since: Date, now: Date, lastStep: StepSample?) -> Output {
        var minutes: [ZeppActivityMinute] = [], manual: [ZeppHeartRateReading] = []
        var resting: [ZeppHeartRateReading] = [], hrv: [ZeppHRVReading] = []
        var temperatures: [ZeppTemperatureMinute] = [], sessions: [ZeppSleepSession] = []
        var out = Output()
        for round in rounds {
            switch round.records {
            case .activity(let r): minutes += r
            case .manualHeartRate(let r): manual += r
            case .restingHeartRate(let r): resting += r
            case .hrv(let r): hrv += r
            case .temperature(let r): temperatures += r
            case .sleepSession(let r): sessions += r
            case .spo2(let r): out.streams.spo2 += r.compactMap { spo2($0.time, $0.percent) }
            case .sleepSpO2(let r): out.streams.spo2 += r.compactMap { spo2($0.time, $0.percent) }
            case .sleepRespiratoryRate(let r): out.streams.resp += r.compactMap(respiration)
            default: break
            }
        }

        out.streams.hr = minutes.compactMap { heartRate($0.time, $0.heartRate) }
            + manual.compactMap { heartRate($0.time, $0.beatsPerMinute) }
        out.streams.steps = steps(minutes, now: now, lastStep: lastStep)

        let all = sessions.compactMap { night($0, hrv: hrv, resting: resting, now: now) }
        out.nights = SleepSessionDedup.dedupe(all.filter { $0.startTs >= ts(since) }).kept

        // A per-minute skin reading off the wrist is room or charger temperature, so it counts only in a
        // plausible band, inside a sleep window, in a minute the strap itself marked as worn.
        var worn = Set<Int>()
        for m in minutes where m.kind != ZeppActivityMinute.kindNotWorn && m.kind != ZeppActivityMinute.kindCharging {
            worn.insert(ts(m.time) / 60)
        }
        for reading in temperatures {
            let at = ts(reading.time)
            guard let celsius = reading.celsius, (30.0...42.0).contains(celsius), worn.contains(at / 60),
                  all.contains(where: { $0.startTs <= at && at < $0.endTs }) else { continue }
            out.streams.skinTemp.append(SkinTempSample(ts: at, raw: Int((celsius * 100).rounded()), unit: "centi_c"))
        }
        return out
    }

    private static func ts(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    private static func heartRate(_ time: Date, _ bpm: Int?) -> HRSample? {
        guard let bpm, (30...220).contains(bpm) else { return nil }
        return HRSample(ts: ts(time), bpm: bpm)
    }

    private static func spo2(_ time: Date, _ percent: Int?) -> SpO2Sample? {
        guard let percent, (70...100).contains(percent) else { return nil }
        return SpO2Sample(ts: ts(time), red: percent, ir: 0, unit: "raw")
    }

    private static func respiration(_ reading: ZeppRespiratoryRateReading) -> RespSample? {
        guard reading.breathsPerMinute > 0 else { return nil }
        return RespSample(ts: ts(reading.time),
                          raw: OuraRespScale.milliBpm(fromBreathsPerMin: Double(reading.breathsPerMinute)),
                          unit: OuraRespScale.unitTag)
    }

    static func steps(_ minutes: [ZeppActivityMinute], now: Date, lastStep: StepSample?) -> [StepSample] {
        // The running minute may still grow, and a stored row is never rewritten: leave it for the next sync.
        let cutoff = ts(now) - 120
        let fresh = minutes.sorted { $0.time < $1.time }
            .filter { ts($0.time) > (lastStep?.ts ?? 0) && ts($0.time) < cutoff }
        guard let first = fresh.first else { return [] }
        var counter = lastStep?.counter ?? 0
        // Steps are counted as differences, so the very first minute needs a baseline row before it.
        var out = lastStep == nil ? [StepSample(ts: ts(first.time) - 60, counter: 0)] : []
        var previous = lastStep?.ts ?? 0
        for minute in fresh where ts(minute.time) > previous {
            guard let count = minute.stepCount else { continue }
            counter = (counter + count) & 0xFFFF
            previous = ts(minute.time)
            out.append(StepSample(ts: previous, counter: counter))
        }
        return out
    }

    /// One strap-staged session. nil when it holds no sleep, is implausibly long, or ends in the future.
    static func night(_ session: ZeppSleepSession, hrv: [ZeppHRVReading], resting: [ZeppHeartRateReading],
                      now: Date) -> CachedSleepSession? {
        var segments: [StageSegment] = []
        for stage in session.stages.sorted(by: { $0.start < $1.start }) {
            let start = max(ts(stage.start), segments.last?.end ?? Int.min), end = ts(stage.segmentEnd)
            guard end > start else { continue }
            let name: String
            switch stage.kind {
            case .awake: name = "wake"
            case .deep: name = "deep"
            case .rem: name = "rem"
            case .light, .other: name = "light"
            }
            segments.append(StageSegment(start: start, end: end, stage: name))
        }
        guard let start = segments.first?.start, let end = segments.last?.end,
              end - start <= 20 * 3600, end <= ts(now) + 3600 else { return nil }
        var asleep = 0, inBed = 0
        for segment in segments {
            inBed += segment.end - segment.start
            if segment.stage != "wake" { asleep += segment.end - segment.start }
        }
        guard asleep > 0 else { return nil }
        let rmssd = hrv.filter { $0.milliseconds > 0 && (start...end).contains(ts($0.time)) }.map { Double($0.milliseconds) }
        let morning = resting.filter { (start...(end + 6 * 3600)).contains(ts($0.time)) }.sorted { $0.time < $1.time }
        return CachedSleepSession(startTs: start, endTs: end, efficiency: Double(asleep) / Double(inBed),
                                  restingHr: morning.compactMap { $0.beatsPerMinute }.last,
                                  avgHrv: rmssd.isEmpty ? nil : rmssd.reduce(0, +) / Double(rmssd.count),
                                  stagesJSON: AnalyticsEngine.encodeStages(segments))
    }
}

// MARK: - Source

/// The Amazfit Helio Strap, talked to directly (no Zepp app, no cloud): authenticate, copy the banked
/// history into the on-device store, and stream live heart rate while the app is on screen.
///
/// Same isolation as every other `LiveHRSource`: its OWN central, no reference to `BLEManager`. History is
/// always acknowledged with "keep", so nothing is ever deleted from the strap. All protocol decisions live
/// in `ZeppProtocol`; this file only moves bytes and rows.
@MainActor
final class HelioSource: NSObject, ObservableObject {
    private enum Setup { case servicesList, battery, time, done }
    private enum NotifyPurpose { case auth, fetch }

    private static let restoreID = "com.noop.helio.central"
    private static let plan: [ZeppFetchType] = [.sleepSession, .activity, .restingHeartRate, .hrv,
                                                .sleepRespiratoryRate, .sleepSpO2, .spo2, .manualHeartRate, .temperature]
    /// Every sync re-reads this much before the last one. Inserts ignore rows that already exist, so it
    /// costs only air time, and a night is always seen whole together with its HRV and temperatures.
    /// ponytail: one shared cursor with an overlap; per-type cursors if the strap's battery suffers.
    private static let overlap: TimeInterval = 36 * 3600
    private static let firstSync: TimeInterval = 7 * 86_400
    private static let autoSyncInterval: TimeInterval = 30 * 60

    private let live: LiveState
    private let deviceId: String
    private let key: ZeppAuthKey
    private let storeHandle: () async -> WhoopStore?
    private let log: (String) -> Void

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var targetID: UUID?
    private var stopped = false
    /// Consecutive "wrong key" answers. One can be a hiccup; after three the strap is left alone until the
    /// key is changed or the app restarts.
    private var keyRefusals = 0
    private var retryAt: Date?

    private var characteristics: [ZeppCharacteristic: CBCharacteristic] = [:]
    private var servicesLeft = 0
    private var writeQueue: [ZeppWrite] = []
    private var pendingNotify: Set<ZeppCharacteristic> = []
    private var notifyPurpose: NotifyPurpose?

    private var link: ZeppLink?
    private var services: ZeppServicesList?
    private var setup: Setup?
    private var deadline: Date?

    private var fetch: ZeppHistoryFetch?
    private var fetchSince = Date()
    private var rounds: [ZeppParsedRecords] = []
    private var failedTypes: Set<ZeppFetchType> = []
    private var storing = false
    private var lastSync: Date?

    private var heartRateOn = false
    private var heartRateBuffer = Streams()
    private var timer: Timer?
    private var inForeground = true
    private var observers: [NSObjectProtocol] = []

    init(live: LiveState, deviceId: String, key: ZeppAuthKey,
         storeHandle: @escaping () async -> WhoopStore?, log: @escaping (String) -> Void) {
        self.live = live
        self.deviceId = deviceId
        self.key = key
        self.storeHandle = storeHandle
        self.log = log
        super.init()
        #if os(iOS)
        inForeground = UIApplication.shared.applicationState != .background
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreID])
        observe(UIApplication.didBecomeActiveNotification) { source in
            source.inForeground = true
            source.syncNow(ifOlderThan: 5 * 60)
            source.startHeartRate()
        }
        observe(UIApplication.didEnterBackgroundNotification) { source in
            source.inForeground = false
            source.stopHeartRate()
        }
        #else
        central = CBCentralManager(delegate: self, queue: nil)
        #endif
    }

    private func observe(_ name: Notification.Name, _ body: @escaping @MainActor (HelioSource) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        })
    }

    // MARK: Connect

    func connect(_ id: UUID) {
        // iOS may have restored the peripheral of an earlier strap before this call.
        if let current = peripheral, current.identifier != id {
            if central.state == .poweredOn { central.cancelPeripheralConnection(current) }
            peripheral = nil
        }
        targetID = id
        reconnect()
    }

    func scan() {
        reconnect()
    }

    func stop() {
        stopHeartRate()
        stopped = true
        if central.state == .poweredOn {
            central.stopScan()
            if let peripheral { central.cancelPeripheralConnection(peripheral) }
        }
        linkEnded()
        peripheral = nil
        live.pairingHint = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        timer?.invalidate()
        timer = nil
    }

    /// Ask for the strap and keep asking: a CoreBluetooth connect has no timeout, so iOS completes it (and
    /// wakes the app) whenever the strap next comes into range.
    private func reconnect() {
        guard !stopped, keyRefusals < 3, central.state == .poweredOn else { return }
        startTimer()
        if let peripheral {
            guard peripheral.state != .connected else { return }
            central.connect(peripheral, options: nil)
        } else if let id = targetID, let cached = central.retrievePeripherals(withIdentifiers: [id]).first {
            adopt(cached)
            central.connect(cached, options: nil)
        } else {
            log("Helio: looking for the strap")
            central.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    private func adopt(_ found: CBPeripheral) {
        peripheral = found
        found.delegate = self
    }

    /// Give up this link and ask for a new one later. The timer that does it stands still while iOS has the
    /// app suspended; the app's background refresh and the next opening ask again through `syncNow`.
    private func drop(retryIn seconds: TimeInterval) {
        deadline = nil
        retryAt = Date().addingTimeInterval(seconds)
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
    }

    private func linkEnded() {
        if fetch != nil || notifyPurpose == .fetch { abandonFetch() }
        flushHeartRate()
        characteristics = [:]
        writeQueue = []
        pendingNotify = []
        notifyPurpose = nil
        link = nil
        services = nil
        setup = nil
        deadline = nil
        heartRateOn = false
        live.connected = false
        live.streamingLiveHR = false
        live.heartRate = nil
    }

    // MARK: Timer

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let now = Date()
        if let at = retryAt, now >= at {
            retryAt = nil
            reconnect()
        }
        if let limit = deadline, now >= limit {
            deadline = nil
            timedOut()
        }
        if heartRateOn { send(ZeppEndpoint.heartRate, ZeppHeartRateControl.keepRunning) }
        syncNow(ifOlderThan: Self.autoSyncInterval)
    }

    private func timedOut() {
        if fetch != nil || notifyPurpose == .fetch {
            interruptFetch("no data for a while")
        } else if let step = setup {
            advanceSetup(from: step)
        } else {
            authenticationFailed("no answer")
        }
    }

    // MARK: Session

    private func startSession() {
        guard characteristics[.chunkedRead] != nil, let writer = characteristics[.chunkedWrite], let peripheral else {
            log("Helio: WARNING the strap does not offer the expected data channel")
            drop(retryIn: 300)
            return
        }
        link = ZeppLink(authKey: key, maxWriteLength: peripheral.maximumWriteValueLength(for: .withoutResponse))
        deadline = Date().addingTimeInterval(10)
        let notifiable = writer.properties.contains(.notify) || writer.properties.contains(.indicate)
        requestNotify(notifiable ? [.chunkedRead, .chunkedWrite] : [.chunkedRead], for: .auth)
    }

    private func requestNotify(_ wanted: Set<ZeppCharacteristic>, for purpose: NotifyPurpose) {
        notifyPurpose = purpose
        pendingNotify = wanted
        for which in wanted { setNotify(which, true) }
        // On a link iOS kept alive across a relaunch they are already on, and may not be confirmed again.
        for which in wanted where characteristics[which]?.isNotifying == true { notifyConfirmed(which, failed: false) }
    }

    private func setNotify(_ which: ZeppCharacteristic, _ on: Bool) {
        guard let characteristic = characteristics[which] else { return }
        peripheral?.setNotifyValue(on, for: characteristic)
    }

    private func notifyConfirmed(_ which: ZeppCharacteristic, failed: Bool) {
        guard pendingNotify.contains(which), let purpose = notifyPurpose else { return }
        pendingNotify.remove(which)
        if failed {
            if purpose == .auth { authenticationFailed("notifications refused") } else { interruptFetch("notifications refused") }
            return
        }
        guard pendingNotify.isEmpty else { return }
        notifyPurpose = nil
        switch purpose {
        case .auth: if let out = link?.startAuthentication() { handle(out) }
        case .fetch: startFetch()
        }
    }

    private func authenticationFailed(_ reason: String) {
        log("Helio: WARNING sign-in to the strap failed (\(reason))")
        live.pairingHint = String(localized: "Your strap didn't answer NOOP. If the Zepp app is installed, turn off Bluetooth for it in iOS Settings. NOOP keeps trying.")
        drop(retryIn: 300)
    }

    private func handle(_ out: ZeppLink.Output) {
        for item in out.writes { write(item) }
        for event in out.events {
            switch event {
            case .authenticated:
                log("Helio: connected and authenticated")
                keyRefusals = 0
                live.pairingHint = nil
                live.connected = true
                if characteristics[.chunkedWrite]?.isNotifying == true { setNotify(.chunkedWrite, false) }
                setup = .servicesList
                deadline = Date().addingTimeInterval(5)
                send(ZeppEndpoint.servicesList, ZeppServicesList.request)
            case .authenticationFailed(.wrongAuthKey):
                keyRefusals += 1
                log("Helio: WARNING the strap refused the key (\(keyRefusals) of 3)")
                live.pairingHint = String(localized: "Your strap refused its key. Set a new one with Change strap key in the device menu. A strap that was unpaired in Zepp or reset gets a new key.")
                drop(retryIn: 300)
            case .authenticationFailed(let failure):
                authenticationFailed("\(failure)")
            case .message(let message):
                handle(message)
            case .undecryptable(let endpoint):
                log("Helio: could not read a message on endpoint \(endpoint)")
            case .deviceChunkAck, .droppedChunk:
                break
            }
        }
    }

    private func handle(_ message: ZeppMessage) {
        let payload = message.payload
        switch message.endpoint {
        case ZeppEndpoint.servicesList where setup == .servicesList:
            if let list = ZeppServicesList.parse(payload) {
                services = list
                link?.apply(servicesList: list)
            }
            advanceSetup(from: .servicesList)
        case ZeppEndpoint.battery:
            if let battery = ZeppBatteryStatus.parse(payload) { live.setBattery(Double(battery.level)) }
            advanceSetup(from: .battery)
        case ZeppEndpoint.time:
            if !ZeppTimeCommand.isSuccessReply(payload) { log("Helio: unexpected answer to setting the clock") }
            advanceSetup(from: .time)
        case ZeppEndpoint.connection:
            if payload.first == 0x03 {
                send(ZeppEndpoint.connection, [0x04])
            } else if payload.first == 0x02, payload.count >= 3, let peripheral {
                let announced = Int(payload[1]) | Int(payload[2]) << 8
                if announced >= 20 {
                    link?.setMaxWriteLength(min(announced, peripheral.maximumWriteValueLength(for: .withoutResponse)))
                }
            }
        default:
            break
        }
    }

    /// Services list → battery → clock → ready. A step the strap does not offer is skipped; one it does not
    /// answer runs into the deadline, which moves on from it.
    private func advanceSetup(from step: Setup) {
        guard setup == step, step != .done else { return }
        deadline = Date().addingTimeInterval(5)
        if step == .servicesList {
            setup = .battery
            if requestBattery() { return }
        }
        if step != .time {
            setup = .time
            if services?.contains(ZeppEndpoint.time) == true {
                send(ZeppEndpoint.time, ZeppTimeCommand.setTime(Date(), timeZone: .current))
                return
            }
        }
        setup = .done
        deadline = nil
        syncNow(ifOlderThan: 5 * 60)
        startHeartRate()
    }

    @discardableResult
    private func requestBattery() -> Bool {
        guard services?.contains(ZeppEndpoint.battery) == true else { return false }
        send(ZeppEndpoint.battery, ZeppBatteryStatus.request)
        return true
    }

    private func send(_ endpoint: UInt16, _ payload: [UInt8]) {
        do {
            let writes = try link?.send(endpoint: endpoint, payload: payload) ?? []
            for item in writes { write(item) }
        } catch {
            log("Helio: WARNING could not send on endpoint \(endpoint)")
        }
    }

    private func write(_ item: ZeppWrite) {
        writeQueue.append(item)
        flushWrites()
    }

    private func flushWrites() {
        guard let peripheral else { return }
        while let next = writeQueue.first {
            guard let characteristic = characteristics[next.characteristic] else {
                writeQueue.removeFirst()
                continue
            }
            let withoutResponse = characteristic.properties.contains(.writeWithoutResponse)
            if withoutResponse, !peripheral.canSendWriteWithoutResponse { return }
            writeQueue.removeFirst()
            peripheral.writeValue(Data(next.bytes), for: characteristic, type: withoutResponse ? .withoutResponse : .withResponse)
        }
    }

    // MARK: History

    var isSyncing: Bool { fetch != nil || notifyPurpose == .fetch || storing }

    /// Copy new history off the strap. Does nothing while a sync runs or when the last one is recent enough.
    /// Without a link, an explicit request (`age` 0) or the app coming to the front cuts short a pending
    /// retry; the connect itself then syncs.
    func syncNow(ifOlderThan age: TimeInterval = 0) {
        guard !stopped, !isSyncing else { return }
        guard setup == .done else {
            if age < Self.autoSyncInterval, retryAt != nil {
                retryAt = nil
                reconnect()
            }
            return
        }
        if let lastSync, Date().timeIntervalSince(lastSync) < age { return }
        guard characteristics[.activityControl] != nil, characteristics[.activityData] != nil else { return }
        lastSync = Date()
        stopHeartRate()
        live.syncChunksThisSession = 0
        live.backfilling = true
        deadline = Date().addingTimeInterval(10)
        requestNotify([.activityControl, .activityData], for: .fetch)
    }

    private var cursorKey: String { "com.noop.helio.historyCursor.\(deviceId)" }

    private func startFetch() {
        let now = Date()
        let cursor = UserDefaults.standard.double(forKey: cursorKey)
        fetchSince = cursor > 0
            ? max(Date(timeIntervalSince1970: cursor - Self.overlap), now.addingTimeInterval(-30 * 86_400))
            : now.addingTimeInterval(-Self.firstSync)
        rounds = []
        failedTypes = []
        log("Helio: sync started")
        // `.keepOnDevice`: the strap keeps its history, whatever happens here.
        let since = fetchSince
        var machine = ZeppHistoryFetch(plan: Self.plan.map { (type: $0, since: since) }, now: now,
                                       configuration: .init(ackPolicy: .keepOnDevice))
        let actions = machine.start()
        fetch = machine
        perform(actions)
    }

    private func perform(_ actions: [ZeppHistoryFetch.Action]) {
        deadline = Date().addingTimeInterval(90)
        for action in actions {
            switch action {
            case .sendControl(let bytes):
                write(ZeppWrite(.activityControl, bytes))
            case .roundReady(let round):
                rounds.append(round.parsed)
                live.syncChunksThisSession = rounds.count
                // Rows are banked together once every type is in (a night needs its HRV). Nothing can be lost
                // in between: the strap keeps its copy and the cursor moves only after the store accepted it.
                if let next = fetch?.commit(roundID: round.id, durable: true) { perform(next) }
            case .roundFailed(let type, let failure):
                log("Helio: \(type.displayName) not read (\(failure.description))")
                // A refused start means this strap or firmware does not have that type.
                if case .startRefused = failure {} else { failedTypes.insert(type) }
            case .noData:
                break
            case .finished:
                finishFetch()
            }
        }
    }

    private func finishFetch() {
        fetch = nil
        deadline = nil
        setNotify(.activityControl, false)
        setNotify(.activityData, false)
        storing = true
        let batch = rounds, since = fetchSince
        rounds = []
        Task { [weak self] in await self?.save(batch, since: since) }
        requestBattery()
        startHeartRate()
    }

    private func abandonFetch() {
        log("Helio: sync interrupted, trying again later")
        fetch = nil
        notifyPurpose = nil
        pendingNotify = []
        rounds = []
        lastSync = nil
        live.backfilling = false
    }

    /// A link that stalled is not trusted for the next attempt.
    private func interruptFetch(_ reason: String) {
        log("Helio: WARNING \(reason)")
        abandonFetch()
        drop(retryIn: 60)
    }

    private func save(_ batch: [ZeppParsedRecords], since: Date) async {
        defer {
            storing = false
            live.backfilling = false
        }
        guard let store = await storeHandle() else { return }
        let now = Date(), nowTs = Int(now.timeIntervalSince1970)
        do {
            let known = try await store.stepSamples(deviceId: deviceId, from: nowTs - 31 * 86_400, to: nowTs, limit: 100_000)
            let mapped = HelioMapper.map(batch, since: since, now: now, lastStep: known.last)
            _ = try await store.insert(mapped.streams, deviceId: deviceId)
            for night in mapped.nights { try await bank(night, in: store) }
            // The two that carry the day and the night must be in before the window moves on; the others
            // get another chance through the overlap.
            if failedTypes.isDisjoint(with: [.activity, .sleepSession]) {
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: cursorKey)
            }
            log("Helio: sync done, \(mapped.streams.hr.count) heart-rate rows, \(mapped.nights.count) nights")
            live.backfilling = false
            // `AppModel` scores the new data off this stamp.
            live.lastSyncedAt = now.timeIntervalSince1970
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "lastSyncedAt")
        } catch {
            log("Helio: WARNING saving the sync failed (\(error.localizedDescription))")
        }
    }

    /// The strap's newest version of a night replaces its older ones, but never a night the user corrected.
    private func bank(_ night: CachedSleepSession, in store: WhoopStore) async throws {
        let stored = try await store.sleepSessions(deviceId: deviceId, from: night.startTs - 86_400,
                                                   to: night.endTs + 86_400, limit: 64)
        let same = stored.filter { $0.startTs != night.startTs && SleepSessionDedup.isDuplicate(night, $0) }
        guard !same.contains(where: { $0.userEdited }) else { return }
        _ = try await store.upsertSleepSessions([night], deviceId: deviceId)
        for old in same { _ = try await store.deleteSleepSession(deviceId: deviceId, startTs: old.startTs) }
    }

    // MARK: Live heart rate

    /// Only on screen: continuous measuring costs the strap battery, and the history has every minute anyway.
    private func startHeartRate() {
        guard inForeground, setup == .done, !heartRateOn, fetch == nil, notifyPurpose == nil,
              characteristics[.heartRateMeasurement] != nil,
              services?.contains(ZeppEndpoint.heartRate) == true else { return }
        heartRateOn = true
        setNotify(.heartRateMeasurement, true)
        send(ZeppEndpoint.heartRate, ZeppHeartRateControl.start)
    }

    private func stopHeartRate() {
        guard heartRateOn else { return }
        heartRateOn = false
        send(ZeppEndpoint.heartRate, ZeppHeartRateControl.stop)
        setNotify(.heartRateMeasurement, false)
        live.streamingLiveHR = false
        flushHeartRate()
    }

    private func receivedHeartRate(_ bytes: [UInt8]) {
        guard heartRateOn, let bpm = ZeppHeartRateMeasurement.parse(bytes)?.beatsPerMinute,
              (30...220).contains(bpm) else { return }
        live.heartRate = bpm
        live.streamingLiveHR = true
        heartRateBuffer.hr.append(HRSample(ts: Int(Date().timeIntervalSince1970), bpm: bpm))
        if heartRateBuffer.hr.count >= 30 { flushHeartRate() }
    }

    private func flushHeartRate() {
        guard !heartRateBuffer.hr.isEmpty else { return }
        let batch = heartRateBuffer, id = deviceId, handle = storeHandle
        heartRateBuffer = Streams()
        Task { if let store = await handle() { _ = try? await store.insert(batch, deviceId: id) } }
    }

    private func received(_ which: ZeppCharacteristic, _ bytes: [UInt8]) {
        switch which {
        case .chunkedRead, .chunkedWrite:
            if let out = link?.receive(bytes) { handle(out) }
        case .activityControl:
            if let actions = fetch?.receiveControl(bytes) { perform(actions) }
        case .activityData:
            if let actions = fetch?.receiveData(bytes) { perform(actions) }
        case .heartRateMeasurement:
            receivedHeartRate(bytes)
        default:
            break
        }
    }

    private func known(_ characteristic: CBCharacteristic) -> ZeppCharacteristic? {
        ZeppCharacteristic.allCases.first { CBUUID(string: $0.uuidString) == characteristic.uuid }
    }
}

extension HelioSource: LiveHRSource {}

// MARK: - CBCentralManagerDelegate

extension HelioSource: @preconcurrency CBCentralManagerDelegate {
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first else { return }
        // The process that held the encrypted session is gone, so a surviving link signs in again. That
        // waits for poweredOn: no peripheral call is valid before it.
        adopt(restored)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            linkEnded()
            return
        }
        if let peripheral, peripheral.state == .connected, !stopped {
            startTimer()
            centralManager(central, didConnect: peripheral)
        } else {
            reconnect()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        guard ZeppDeviceModel.match(advertisedName: name) == .helioStrap else { return }
        if let targetID, targetID != peripheral.identifier { return }
        central.stopScan()
        adopt(peripheral)
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !stopped else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        retryAt = nil
        characteristics = [:]
        deadline = Date().addingTimeInterval(20)
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        log("Helio: connect failed")
        retryAt = Date().addingTimeInterval(5)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        // A late callback for a strap this source has already moved on from is not this link's end.
        guard !stopped, peripheral.identifier == self.peripheral?.identifier else { return }
        log("Helio: disconnected")
        linkEnded()
        if retryAt == nil { reconnect() }
    }
}

// MARK: - CBPeripheralDelegate

extension HelioSource: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        // The firmware-update service is never touched.
        let wanted = (peripheral.services ?? []).filter { $0.uuid != CBUUID(string: ZeppGATT.firmwareUpdateServiceUUID) }
        guard error == nil, !wanted.isEmpty else {
            drop(retryIn: 30)
            return
        }
        servicesLeft = wanted.count
        for service in wanted { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            if let which = known(characteristic) { characteristics[which] = characteristic }
        }
        servicesLeft -= 1
        if servicesLeft == 0 { startSession() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let which = known(characteristic), characteristic.isNotifying || error != nil else { return }
        notifyConfirmed(which, failed: error != nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value, let which = known(characteristic) else { return }
        received(which, [UInt8](value))
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        flushWrites()
    }
}
