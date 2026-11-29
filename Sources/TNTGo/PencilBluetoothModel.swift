import AppKit
import Combine
@preconcurrency import CoreBluetooth
import Foundation
import IOBluetooth
import TNTCore

/// The pencil session facade: CoreBluetooth scanning/connection plus the
/// shared published state both transports feed.
///
/// Two components carry the specialized halves:
/// - `PencilClassicSession` owns every IOBluetooth interaction (inquiry,
///   pairing, SDP, RFCOMM) and reports high-level events.
/// - `PencilButtonGestureCoordinator` owns the button state machines shared
///   by both transports.
///
/// `handleClassicEvent(_:)` and the gesture handlers apply the events to the
/// published state with the exact log strings and ordering the diagnostics
/// view has always shown.
@MainActor
final class PencilBluetoothModel: NSObject, ObservableObject {
    enum Transport: String, Sendable {
        case bluetoothLE = "蓝牙 LE"
        case bluetoothClassic = "蓝牙经典"
    }

    struct Candidate: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let transport: Transport
        let detail: String
    }

    @Published private(set) var statusText = "尚未搜索"
    @Published private(set) var isScanning = false
    @Published private(set) var isConnected = false
    @Published private(set) var isConnecting = false
    @Published private(set) var connectedTransport: Transport?
    @Published private(set) var connectedName: String?
    @Published private(set) var batteryLevel: Int?
    @Published private(set) var chargingState: PencilChargingState = .unknown
    @Published private(set) var buttonEventCount = 0
    @Published private(set) var lastButtonEventAt: Date?
    @Published private(set) var lastButtonGesture: PencilButtonGestureEvent?
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var services: [String] = []
    @Published private(set) var logLines: [String] = []
    @Published private(set) var pairingNumericValue: UInt32?
    @Published private(set) var pairingNeedsConfirmation = false
    @Published private(set) var pairingNeedsPIN = false
    @Published var lastError: String?

    private static let peripheralName = "Smartisan Pencil"
    private static let batteryLevelUUID = CBUUID(string: "2A19")
    private static let manufacturerNameUUID = CBUUID(string: "2A29")
    private static let modelNumberUUID = CBUUID(string: "2A24")
    private static let serialNumberUUID = CBUUID(string: "2A25")
    private static let firmwareRevisionUUID = CBUUID(string: "2A26")
    private static let hardwareRevisionUUID = CBUUID(string: "2A27")
    private static let pnpIDUUID = CBUUID(string: "2A50")
    private static let buttonEventUUID = CBUUID(string: "2088")
    private static let buttonReportUUID = CBUUID(string: "2288")
    private static let chargingStatusUUID = CBUUID(string: "2090")
    private static let rememberedPeripheralKey = "PencilPeripheralUUID"
    private static let chargingHeartbeatTimeout: TimeInterval = 30

    private var central: CBCentralManager?
    private var wantsBLEScan = false
    private var bleTarget: CBPeripheral?
    private var bleCandidates: [UUID: CBPeripheral] = [:]
    private var bleRSSI: [UUID: Int] = [:]
    private var scanStopTimer: Timer?
    private var reconnectTimer: Timer?
    private var chargingStateTimer: Timer?
    private var shouldStayConnected = false
    private var hasReportedNoMatch = false
    // Exponential backoff for auto-reconnect: 2, 4, 8, 16, then a 30 s cap.
    // Reset the moment a connection succeeds.
    private var reconnectAttempts = 0
    private static let maximumReconnectDelay: TimeInterval = 30

    private let buttons = PencilButtonGestureCoordinator()
    private let classic = PencilClassicSession()

    var onButtonGesture: ((PencilButtonGestureEvent) -> Void)?

    override init() {
        super.init()
        buttons.onLog = { [weak self] line in self?.appendLog(line) }
        buttons.onGesture = { [weak self] event in self?.handleButtonGesture(event) }
        classic.onEvent = { [weak self] event in self?.handleClassicEvent(event) }
    }

    static var hasRememberedPeripheral: Bool {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: rememberedPeripheralKey) != nil { return true }
        return defaults.dictionaryRepresentation().keys.contains {
            $0.hasPrefix("PencilPeripheralName.")
        }
    }

    private var centralStateText: String {
        guard let central else { return "蓝牙尚未启动" }
        switch central.state {
        case .poweredOn:
            return CBManager.authorization == .allowedAlways ? "蓝牙已就绪" : "蓝牙已就绪（权限状态 \(CBManager.authorization.rawValue)）"
        case .poweredOff: return "Mac 蓝牙已关闭"
        case .unauthorized: return "未授予蓝牙权限"
        case .unsupported: return "此 Mac 不支持蓝牙 LE"
        case .resetting: return "蓝牙正在重置"
        case .unknown: return "正在读取蓝牙状态"
        @unknown default: return "蓝牙状态未知"
        }
    }

    func start() {
        shouldStayConnected = true
        guard central == nil else {
            if central?.state == .poweredOn { restoreAndConnectRememberedPeripheral() }
            return
        }
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
        appendLog(centralStateText)
    }

    func stop() {
        shouldStayConnected = false
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        buttons.reset()
        scanStopTimer?.invalidate()
        scanStopTimer = nil
        wantsBLEScan = false
        central?.stopScan()
        if let peripheral = bleTarget, peripheral.state == .connected {
            central?.cancelPeripheralConnection(peripheral)
        }
        bleTarget = nil
        classic.stop()
        isScanning = false
        isConnecting = false
        isConnected = false
        connectedTransport = nil
        connectedName = nil
        batteryLevel = nil
        resetChargingObservation()
    }

    func scan() {
        lastError = nil
        pairingNumericValue = nil
        pairingNeedsConfirmation = false
        pairingNeedsPIN = false
        candidates.removeAll()
        services.removeAll()
        bleCandidates.removeAll()
        bleRSSI.removeAll()
        classic.clearCandidates()
        hasReportedNoMatch = false
        wantsBLEScan = true
        isScanning = true
        statusText = "正在搜索 \(Self.peripheralName)…"
        appendLog("开始双模搜索：CoreBluetooth + Bluetooth Classic")

        start()
        if central?.state == .poweredOn {
            beginBLEScan()
        } else {
            appendLog("等待蓝牙可用后开始 LE 搜索：\(centralStateText)")
        }
        classic.beginInquiry()

        scanStopTimer?.invalidate()
        let timer = Timer(timeInterval: 20, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finishScan() }
        }
        scanStopTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func connect(_ candidate: Candidate) {
        lastError = nil
        switch candidate.transport {
        case .bluetoothLE:
            guard let uuid = UUID(uuidString: candidate.id), let peripheral = bleCandidates[uuid] else {
                lastError = "BLE 设备句柄已失效，请重新搜索。"
                return
            }
            connectBLE(peripheral)
        case .bluetoothClassic:
            guard let device = classic.candidates[candidate.id] else {
                lastError = "经典蓝牙设备句柄已失效，请重新搜索。"
                return
            }
            connectClassic(device)
        }
    }

    func disconnect() {
        shouldStayConnected = false
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        buttons.reset()
        if let peripheral = bleTarget {
            bleTarget = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        classic.disconnect()
        isConnected = false
        isConnecting = false
        connectedTransport = nil
        connectedName = nil
        batteryLevel = nil
        resetChargingObservation()
        services.removeAll()
        statusText = "已断开"
        appendLog("已主动断开笔连接")
        lastError = nil
    }

    func confirmPairing(_ accepted: Bool) {
        guard classic.hasActivePairing else { return }
        classic.replyUserConfirmation(accepted)
        pairingNumericValue = nil
        pairingNeedsConfirmation = false
        appendLog(accepted ? "已确认蓝牙配对数字" : "已拒绝蓝牙配对数字")
    }

    func replyPIN(_ pin: String) {
        guard classic.hasActivePairing else { return }
        let bytes = Array(pin.utf8.prefix(16))
        guard !bytes.isEmpty else {
            lastError = "PIN 不能为空。"
            return
        }
        classic.replyPIN(bytes)
        pairingNeedsPIN = false
        appendLog("已提交配对 PIN")
    }

    func copyDiagnostics() {
        let text = (
            ["状态：\(statusText)",
             "已连接：\(isConnected ? "是" : "否")",
             "连接名称：\(connectedName ?? "无")",
             "电量：\(batteryLevel.map { "\($0)%" } ?? "未知")",
             "充电状态：\(chargingStateDiagnosticText)",
             "功能键事件：\(buttonEventCount)",
             "最近手势：\(lastButtonGesture.map { "\($0.button.rawValue).\($0.gesture.rawValue)" } ?? "无")",
             "服务："] +
            services.map { "  \($0)" } +
            ["日志："] +
            logLines.map { "  \($0)" }
        ).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusText = "诊断信息已复制"
    }

    private func beginBLEScan() {
        guard wantsBLEScan, let central, central.state == .poweredOn else { return }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        appendLog("CoreBluetooth 已开始扫描全部服务")
        restoreRememberedPeripheral(using: central)
    }

    private func restoreRememberedPeripheral(using central: CBCentralManager) {
        let defaults = UserDefaults.standard
        var identifiers: [UUID] = []
        if let value = defaults.string(forKey: Self.rememberedPeripheralKey),
           let uuid = UUID(uuidString: value) {
            identifiers.append(uuid)
        }
        // Migrate UUIDs cached by earlier builds before a dedicated key existed.
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("PencilPeripheralName.") {
            let value = defaults.string(forKey: key) ?? ""
            guard PencilDeviceIdentity.matches(name: value) else { continue }
            let raw = String(key.dropFirst("PencilPeripheralName.".count))
            guard let uuid = UUID(uuidString: raw), !identifiers.contains(uuid) else { continue }
            identifiers.append(uuid)
        }
        guard !identifiers.isEmpty else { return }

        let peripherals = central.retrievePeripherals(withIdentifiers: identifiers)
        for peripheral in peripherals {
            bleCandidates[peripheral.identifier] = peripheral
            if defaults.string(forKey: Self.rememberedPeripheralKey) == nil {
                defaults.set(peripheral.identifier.uuidString, forKey: Self.rememberedPeripheralKey)
            }
            appendLog("已恢复已配对设备，等待广播或唤醒：\(displayName(for: peripheral))")
        }
        refreshCandidates()
    }

    private func restoreAndConnectRememberedPeripheral() {
        guard shouldStayConnected, !wantsBLEScan,
              let central, central.state == .poweredOn,
              bleTarget == nil, !isConnected, !isConnecting else { return }
        restoreRememberedPeripheral(using: central)
        if let peripheral = bleCandidates.values.first(where: {
            Self.matchesPeripheral(name: $0.name ?? "", peripheral: $0)
        }) {
            connectBLE(peripheral)
        }
    }

    private func finishScan() {
        guard isScanning else { return }
        isScanning = false
        wantsBLEScan = false
        scanStopTimer = nil
        central?.stopScan()
        classic.stopInquiry()
        if candidates.isEmpty {
            if CBManager.authorization == .denied || central?.state == .unauthorized {
                statusText = "没有蓝牙权限"
                lastError = "请在系统设置中允许 TNT go 使用蓝牙，然后重新搜索。"
            } else if central?.state == .poweredOff {
                statusText = "Mac 蓝牙已关闭"
                lastError = "请先在系统设置中打开蓝牙。"
            } else {
                statusText = "未发现 \(Self.peripheralName)"
                hasReportedNoMatch = true
                lastError = "请让笔进入配对/唤醒状态，并靠近 Mac 后重试。若其他设备仍连着这支笔，请先在那里断开。"
            }
            appendLog(statusText)
        } else {
            statusText = "已发现 \(candidates.count) 个候选设备"
            appendLog(statusText)
        }
    }

    /// A chosen device ends the search: stop both radios and the 20 s scan
    /// timer, so a later `finishScan` cannot overwrite the connection status
    /// with "已发现 N 个候选设备" after the pen is already connected.
    private func endSearch() {
        scanStopTimer?.invalidate()
        scanStopTimer = nil
        isScanning = false
        wantsBLEScan = false
        central?.stopScan()
        classic.stopInquiry()
    }

    private func connectBLE(_ peripheral: CBPeripheral) {
        guard let central, central.state == .poweredOn else {
            lastError = "蓝牙当前不可用：\(centralStateText)"
            return
        }
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        if let old = bleTarget, old.state != .disconnected {
            central.cancelPeripheralConnection(old)
        }
        bleTarget = peripheral
        peripheral.delegate = self
        isConnecting = true
        isConnected = false
        connectedTransport = .bluetoothLE
        connectedName = displayName(for: peripheral)
        statusText = "正在连接 \(connectedName ?? Self.peripheralName)…"
        endSearch()
        central.connect(peripheral, options: nil)
        appendLog("CoreBluetooth 连接请求已发出：\(connectedName ?? Self.peripheralName)")
    }

    private func connectClassic(_ device: IOBluetoothDevice) {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        isConnecting = true
        isConnected = false
        connectedTransport = .bluetoothClassic
        connectedName = device.nameOrAddress ?? Self.peripheralName
        statusText = "正在配对/连接 \(connectedName ?? Self.peripheralName)…"
        classic.stopInquiry()
        classic.connect(device)
    }

    private func refreshCandidates() {
        var result: [Candidate] = []
        for (uuid, peripheral) in bleCandidates {
            let name = displayName(for: peripheral)
            guard Self.matchesPeripheral(name: peripheral.name ?? "", peripheral: peripheral) else { continue }
            let rssi = bleRSSI[uuid].map { "信号 \($0) dBm" } ?? "已配对，等待笔唤醒"
            result.append(Candidate(
                id: uuid.uuidString,
                name: name,
                transport: .bluetoothLE,
                detail: rssi
            ))
        }
        for (address, device) in classic.candidates {
            let name = device.nameOrAddress ?? ""
            guard Self.matches(name: name) else { continue }
            result.append(Candidate(
                id: address,
                name: name,
                transport: .bluetoothClassic,
                detail: "地址 \(address)"
            ))
        }
        candidates = result.sorted {
            if $0.transport != $1.transport { return $0.transport == .bluetoothLE }
            return $0.name < $1.name
        }
        if !result.isEmpty {
            statusText = "已发现 \(result.count) 个候选设备"
            if !hasReportedNoMatch {
                hasReportedNoMatch = true
                appendLog("发现候选：\(result.map(\.name).joined(separator: ", "))")
            }
        }
    }

    private func displayName(for peripheral: CBPeripheral) -> String {
        if let name = peripheral.name, !name.isEmpty { return name }
        if let cached = UserDefaults.standard.string(forKey: "PencilPeripheralName.\(peripheral.identifier.uuidString)"), !cached.isEmpty {
            return cached
        }
        return Self.peripheralName
    }

    private static func matchesPeripheral(name: String, peripheral: CBPeripheral) -> Bool {
        let cached = UserDefaults.standard.string(
            forKey: "PencilPeripheralName.\(peripheral.identifier.uuidString)"
        ) ?? ""
        return [name, peripheral.name ?? "", cached]
            .filter { !$0.isEmpty }
            .contains(where: matches(name:))
    }

    private static func matches(name: String) -> Bool {
        PencilDeviceIdentity.matches(name: name)
    }

    private func handleBLEValue(_ data: Data, characteristic: CBCharacteristic) {
        let uuid = characteristic.uuid
        let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
        if uuid == Self.batteryLevelUUID, let first = data.first {
            let level = min(Int(first), 100)
            batteryLevel = level
            appendLog("电量更新：\(level)%")
        } else if uuid == Self.buttonReportUUID {
            appendLog("通知 \(uuid.uuidString)：\(hex)")
            data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress,
                      let event = PencilButtonEvent(bytes: base, count: raw.count) else { return }
                buttons.handleButtonEvent(event)
            }
        } else if uuid == Self.buttonEventUUID {
            appendLog("通知 \(uuid.uuidString)：\(hex)")
            data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress,
                      let event = PencilAuxiliaryButtonEvent(bytes: base, count: raw.count) else { return }
                buttons.handleAuxiliaryEvent(event)
            }
        } else if uuid == Self.chargingStatusUUID {
            appendLog("通知 \(uuid.uuidString)：\(hex)")
            if PencilChargingNotification.isChargingHeartbeat(data) {
                updateChargingState(.charging, log: "收到充电心跳")
                scheduleChargingStateExpiry()
            } else {
                appendLog("未识别的充电状态通知，保留当前状态")
            }
        } else if [Self.manufacturerNameUUID, Self.modelNumberUUID, Self.serialNumberUUID,
                   Self.firmwareRevisionUUID, Self.hardwareRevisionUUID, Self.pnpIDUUID].contains(uuid) {
            let value = String(data: data, encoding: .utf8) ?? hex
            appendLog("\(Self.characteristicName(uuid))：\(value)")
        } else {
            appendLog("通知 \(uuid.uuidString)：\(hex)")
        }
    }

    /// Gesture bookkeeping on the published feed, then the action hook. The
    /// double-click de-duplication state lives in the coordinator.
    private func handleButtonGesture(_ event: PencilButtonGestureEvent) {
        buttonEventCount += 1
        lastButtonEventAt = Date()
        lastButtonGesture = event
        appendLog("笔键手势：\(event.button.rawValue).\(event.gesture.rawValue)")
        onButtonGesture?(event)
    }

    private func beginChargingObservation() {
        resetChargingObservation()
        scheduleChargingStateExpiry()
    }

    private func updateChargingState(_ state: PencilChargingState, log reason: String? = nil) {
        guard chargingState != state else { return }
        chargingState = state
        if let reason {
            appendLog("充电状态：\(reason)")
        }
    }

    private func scheduleChargingStateExpiry() {
        chargingStateTimer?.invalidate()
        let timer = Timer(timeInterval: Self.chargingHeartbeatTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isConnected,
                      self.connectedTransport == .bluetoothLE else { return }
                self.chargingStateTimer = nil
                self.updateChargingState(.notCharging, log: "30 秒内未收到充电心跳")
            }
        }
        chargingStateTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func resetChargingObservation() {
        chargingStateTimer?.invalidate()
        chargingStateTimer = nil
        chargingState = .unknown
    }

    private var chargingStateDiagnosticText: String {
        switch chargingState {
        case .unknown: return "未知"
        case .charging: return "正在充电"
        case .notCharging: return "未充电"
        }
    }

    private func cacheName(_ name: String, for peripheral: CBPeripheral) {
        guard !name.isEmpty else { return }
        UserDefaults.standard.set(name, forKey: "PencilPeripheralName.\(peripheral.identifier.uuidString)")
    }

    private func appendLog(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let entry = "\(formatter.string(from: Date())) \(line)"
        logLines.append(entry)
        if logLines.count > 80 { logLines.removeFirst(logLines.count - 80) }
        print("[Pencil] \(entry)")
    }

    private static func characteristicName(_ uuid: CBUUID) -> String {
        switch uuid.uuidString.uppercased() {
        case "2A19": return "Battery Level"
        case "2A29": return "Manufacturer Name"
        case "2A24": return "Model Number"
        case "2A25": return "Serial Number"
        case "2A26": return "Firmware Revision"
        case "2A27": return "Hardware Revision"
        case "2A50": return "PnP ID"
        case "2A00": return "Device Name"
        case "2A01": return "Appearance"
        case "2A4D": return "HID Report"
        case "2A4B": return "HID Report Map"
        case "2A4C": return "HID Control Point"
        case "2A4E": return "HID Protocol Mode"
        default: return "Characteristic \(uuid.uuidString)"
        }
    }

    private static func serviceName(_ uuid: CBUUID) -> String {
        switch uuid.uuidString.uppercased() {
        case "1800": return "Generic Access"
        case "1801": return "Generic Attribute"
        case "180F": return "Battery Service"
        case "1812": return "Human Interface Device"
        case "180A": return "Device Information"
        default: return "Service \(uuid.uuidString)"
        }
    }

    /// Applies a `PencilClassicSession` event to the published state. Every
    /// log string and assignment mirrors the pre-split delegate code, in the
    /// same order the session emits them.
    private func handleClassicEvent(_ event: PencilClassicSession.Event) {
        switch event {
        case .inquiryUnavailable:
            appendLog("无法创建 Bluetooth Classic inquiry")
        case .inquiryStarted:
            appendLog("Bluetooth Classic inquiry 已启动")
        case .inquiryStartFailed(let status):
            appendLog("Bluetooth Classic 搜索启动失败：0x\(PencilClassicSession.hex(status))")
        case .deviceFound(let name, let address):
            if !name.isEmpty {
                appendLog("经典蓝牙发现 \(name) [\(address)]")
            }
            refreshCandidates()
        case .inquiryFinished(let error, let aborted):
            appendLog("Bluetooth Classic 搜索结束：error=\(PencilClassicSession.hex(error)) aborted=\(aborted)")
            if error != kIOReturnSuccess, !aborted {
                appendLog("经典蓝牙搜索错误：0x\(PencilClassicSession.hex(error))")
            }
        case .openingPairedDevice:
            appendLog("设备已配对，直接建立经典蓝牙连接")
        case .pairingRequestStarted:
            appendLog("已开始经典蓝牙配对")
        case .pairingRequestFailed(let status):
            isConnecting = false
            appendLog("经典蓝牙配对启动失败：0x\(PencilClassicSession.hex(status))")
            lastError = "配对启动失败（0x\(PencilClassicSession.hex(status))）"
        case .pairingUnavailable:
            isConnecting = false
            lastError = "无法创建经典蓝牙配对对象。"
        case .pairingBegan:
            statusText = "正在配对…"
            appendLog("经典蓝牙配对开始")
        case .pairingConnecting:
            statusText = "正在建立经典蓝牙链路…"
            appendLog("经典蓝牙正在建立底层连接")
        case .pairingNeedsConfirmation(let numericValue):
            pairingNumericValue = numericValue
            pairingNeedsConfirmation = true
            statusText = "请在界面对照笔端数字后确认"
            appendLog("配对需要确认，数字 \(numericValue)")
        case .pairingNeedsPIN:
            pairingNeedsPIN = true
            statusText = "配对需要输入 PIN"
            appendLog("配对需要 PIN")
        case .pairingSucceeded:
            appendLog("经典蓝牙配对完成")
        case .pairingFailed(let status):
            isConnecting = false
            statusText = "配对失败"
            lastError = "经典蓝牙配对失败（0x\(PencilClassicSession.hex(status))）"
            appendLog("经典蓝牙配对失败：0x\(PencilClassicSession.hex(status))")
        case .connectionOpened(let name):
            isConnecting = false
            isConnected = true
            statusText = "已连接 \(name ?? Self.peripheralName)"
            appendLog("经典蓝牙连接已建立")
        case .connectionFailed(let status):
            appendLog("经典蓝牙连接失败：0x\(PencilClassicSession.hex(status))")
            isConnecting = false
            lastError = "经典蓝牙连接失败（0x\(PencilClassicSession.hex(status))）"
        case .sdpQueryKickFailed(let status):
            appendLog("SDP 服务查询失败：0x\(PencilClassicSession.hex(status))")
        case .sdpFailed(let status):
            isConnecting = false
            appendLog("SDP 查询失败：0x\(PencilClassicSession.hex(status))")
            lastError = "SDP 服务查询失败（0x\(PencilClassicSession.hex(status))）"
        case .sdpServicesDiscovered(let lines):
            isConnecting = false
            isConnected = true
            services = lines
            appendLog("SDP 发现 \(lines.count) 个经典蓝牙服务")
            for line in lines { appendLog("  服务：\(line)") }
        case .serialPortWithoutRFCOMM:
            appendLog("串口服务未提供 RFCOMM channel")
        case .rfcommRequestOpened(let channelID):
            appendLog("已请求打开串口 RFCOMM 通道 \(channelID)")
        case .rfcommRequestFailed(let channelID, let status):
            appendLog("打开串口 RFCOMM 通道 \(channelID) 失败：0x\(PencilClassicSession.hex(status))")
        case .rfcommOpened:
            appendLog("RFCOMM 通道已打开")
        case .rfcommOpenFailed(let status):
            appendLog("RFCOMM 打开失败：0x\(PencilClassicSession.hex(status))")
            lastError = "RFCOMM 打开失败（0x\(PencilClassicSession.hex(status))）"
        case .rfcommData(let data):
            let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
            appendLog("RFCOMM 收到 \(data.count) 字节：\(hex)")
        case .rfcommClosed:
            appendLog("RFCOMM 通道已关闭")
        }
    }
}

extension PencilBluetoothModel: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        appendLog(centralStateText)
        if central.state == .poweredOn {
            if wantsBLEScan {
                beginBLEScan()
            } else if let target = bleTarget, !isConnected, !isConnecting {
                // A radio power cycle kills an in-flight or established link
                // without a usable callback path (didDisconnect kept the
                // target because the user asked to stay connected); re-drive
                // the connect here or the pen would never come back.
                connectBLE(target)
            } else {
                restoreAndConnectRememberedPeripheral()
            }
        } else {
            reconnectTimer?.invalidate()
            reconnectTimer = nil
            // A pending connect cannot complete while the radio is off and
            // its callbacks may never arrive; drop the flag so the next
            // power-on is not blocked by a stale isConnecting.
            isConnecting = false
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        if !localName.isEmpty {
            cacheName(localName, for: peripheral)
        }
        let knownName = peripheral.name ?? localName
        if Self.matchesPeripheral(name: knownName, peripheral: peripheral) {
            bleCandidates[peripheral.identifier] = peripheral
            bleRSSI[peripheral.identifier] = RSSI.intValue
            refreshCandidates()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        reconnectAttempts = 0
        isConnecting = false
        isConnected = true
        bleTarget = peripheral
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.rememberedPeripheralKey)
        connectedName = peripheral.name ?? connectedName
        statusText = "已连接 \(connectedName ?? Self.peripheralName)"
        appendLog("CoreBluetooth 已连接：\(connectedName ?? Self.peripheralName)")
        services.removeAll()
        beginChargingObservation()
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        isConnecting = false
        isConnected = false
        statusText = "连接失败"
        lastError = error?.localizedDescription ?? "CoreBluetooth 连接失败"
        appendLog("CoreBluetooth 连接失败：\(lastError ?? "未知错误")")
        scheduleReconnect(to: peripheral)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        isConnecting = false
        isConnected = false
        batteryLevel = nil
        resetChargingObservation()
        buttons.reset()
        if bleTarget === peripheral, !shouldStayConnected { bleTarget = nil }
        statusText = "连接已断开"
        appendLog("CoreBluetooth 连接断开：\(error?.localizedDescription ?? "无错误")")
        if let error { lastError = error.localizedDescription }
        scheduleReconnect(to: peripheral)
    }

    private func scheduleReconnect(to peripheral: CBPeripheral) {
        guard shouldStayConnected, bleTarget === peripheral,
              let central, central.state == .poweredOn else { return }
        reconnectTimer?.invalidate()
        // Back off as repeated attempts fail so a pen that has been factory
        // reset or unpaired does not pin the radio with an endless 2 s loop.
        let delay = min(2.0 * pow(2.0, Double(reconnectAttempts)), Self.maximumReconnectDelay)
        reconnectAttempts += 1
        statusText = "等待 \(displayName(for: peripheral)) 唤醒后自动重连（\(Int(delay)) 秒）…"
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.shouldStayConnected,
                      self.central?.state == .poweredOn else { return }
                self.reconnectTimer = nil
                self.bleTarget = peripheral
                peripheral.delegate = self
                self.isConnecting = true
                self.connectedTransport = .bluetoothLE
                self.connectedName = self.displayName(for: peripheral)
                self.central?.connect(peripheral, options: nil)
                self.appendLog("正在自动重连 \(self.connectedName ?? Self.peripheralName)")
            }
        }
        reconnectTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

extension PencilBluetoothModel: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didUpdateName name: String) {
        connectedName = name
        cacheName(name, for: peripheral)
        appendLog("设备名称更新：\(name)")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            lastError = error.localizedDescription
            appendLog("服务枚举失败：\(error.localizedDescription)")
            return
        }
        let discovered = peripheral.services ?? []
        services = discovered.map {
            let uuid = $0.uuid.uuidString
            return "\(uuid) · \(Self.serviceName($0.uuid))"
        }
        appendLog("发现 \(discovered.count) 个 GATT 服务")
        for service in discovered {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            lastError = error.localizedDescription
            appendLog("特征枚举失败：\(error.localizedDescription)")
            return
        }
        let characteristics = service.characteristics ?? []
        appendLog("服务 \(Self.serviceName(service.uuid)) 发现 \(characteristics.count) 个特征")
        for characteristic in characteristics {
            appendLog("  特征 \(Self.characteristicName(characteristic.uuid)) 属性 \(Self.propertiesText(characteristic.properties))")
            if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: characteristic)
            }
            if characteristic.properties.contains(.read) {
                peripheral.readValue(for: characteristic)
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            appendLog("订阅 \(Self.characteristicName(characteristic.uuid)) 失败：\(error.localizedDescription)")
        } else {
            appendLog("已订阅 \(Self.characteristicName(characteristic.uuid))：\(characteristic.isNotifying)")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            appendLog("读取 \(Self.characteristicName(characteristic.uuid)) 失败：\(error.localizedDescription)")
            return
        }
        if let data = characteristic.value {
            handleBLEValue(data, characteristic: characteristic)
        }
    }

    private static func propertiesText(_ properties: CBCharacteristicProperties) -> String {
        var parts: [String] = []
        if properties.contains(.read) { parts.append("read") }
        if properties.contains(.write) { parts.append("write") }
        if properties.contains(.writeWithoutResponse) { parts.append("write-no-rsp") }
        if properties.contains(.notify) { parts.append("notify") }
        if properties.contains(.indicate) { parts.append("indicate") }
        if properties.contains(.broadcast) { parts.append("broadcast") }
        if properties.contains(.authenticatedSignedWrites) { parts.append("signed-write") }
        if properties.contains(.extendedProperties) { parts.append("extended") }
        return parts.isEmpty ? "none" : parts.joined(separator: ",")
    }
}
