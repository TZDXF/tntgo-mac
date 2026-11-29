import Foundation
import IOBluetooth
import TNTCore

/// Owns every IOBluetooth interaction for the classic-transport half of the
/// pencil: device inquiry, pairing (numeric confirmation / PIN), SDP lookup
/// and the RFCOMM diagnostics channel.
///
/// The session emits high-level `Event`s; `PencilBluetoothModel` applies them
/// to its published state and logs with the exact strings the user already
/// knows. Object lifecycle (`inquiry`/`pair`/`target`/`rfcommChannel`) never
/// leaks out — the model cannot leave a half-torn-down pairing behind.
@MainActor
final class PencilClassicSession: NSObject {
    enum Event {
        case inquiryUnavailable
        case inquiryStarted
        case inquiryStartFailed(status: IOReturn)
        case deviceFound(name: String, address: String)
        case inquiryFinished(error: IOReturn, aborted: Bool)
        case openingPairedDevice
        case pairingRequestStarted
        case pairingRequestFailed(status: IOReturn)
        case pairingUnavailable
        case pairingBegan
        case pairingConnecting
        case pairingNeedsConfirmation(numericValue: UInt32)
        case pairingNeedsPIN
        case pairingSucceeded
        case pairingFailed(status: IOReturn)
        case connectionOpened(name: String?)
        case connectionFailed(status: IOReturn)
        case sdpQueryKickFailed(status: IOReturn)
        case sdpFailed(status: IOReturn)
        case sdpServicesDiscovered(lines: [String])
        case serialPortWithoutRFCOMM
        case rfcommRequestOpened(channelID: BluetoothRFCOMMChannelID)
        case rfcommRequestFailed(channelID: BluetoothRFCOMMChannelID, status: IOReturn)
        case rfcommOpened
        case rfcommOpenFailed(status: IOReturn)
        case rfcommData(Data)
        case rfcommClosed
    }

    var onEvent: ((Event) -> Void)?

    /// Discovered classic devices by address; merged into the shared
    /// candidate list by the model whenever `deviceFound` fires.
    private(set) var candidates: [String: IOBluetoothDevice] = [:]

    private var inquiry: IOBluetoothDeviceInquiry?
    private var target: IOBluetoothDevice?
    private var pair: IOBluetoothDevicePair?
    private var rfcommChannel: IOBluetoothRFCOMMChannel?

    private static let serialPortServiceUUID16: BluetoothSDPUUID16 = 0x1101

    var hasActivePairing: Bool { pair != nil }

    // MARK: - Lifecycle

    /// Stops and drops every object: inquiry, pairing in flight, RFCOMM
    /// channel and the target device connection.
    func stop() {
        inquiry?.stop()
        inquiry = nil
        pair?.stop()
        pair = nil
        if let rfcommChannel, rfcommChannel.isOpen() {
            rfcommChannel.close()
        }
        rfcommChannel = nil
        if let target, target.isConnected() {
            target.closeConnection()
        }
        target = nil
    }

    /// User-initiated disconnect: close the diagnostics channel and the target
    /// device, but leave an in-flight pairing untouched (matches the original
    /// `disconnect` behavior; `stop` is the full teardown).
    func disconnect() {
        if let rfcommChannel, rfcommChannel.isOpen() { rfcommChannel.close() }
        rfcommChannel = nil
        if let target, target.isConnected() { target.closeConnection() }
        target = nil
    }

    /// Stops a running inquiry without touching connection objects.
    func stopInquiry() {
        inquiry?.stop()
        inquiry = nil
    }

    /// Drops discovered candidates (a new scan starts from scratch).
    func clearCandidates() {
        candidates.removeAll()
    }

    // MARK: - Actions

    func beginInquiry() {
        inquiry?.stop()
        guard let inquiry = IOBluetoothDeviceInquiry(delegate: self) else {
            emit(.inquiryUnavailable)
            return
        }
        inquiry.inquiryLength = 20
        inquiry.updateNewDeviceNames = true
        self.inquiry = inquiry
        let result = inquiry.start()
        emit(result == kIOReturnSuccess ? .inquiryStarted : .inquiryStartFailed(status: result))
    }

    func connect(_ device: IOBluetoothDevice) {
        target = device
        if device.isPaired() {
            emit(.openingPairedDevice)
            openConnection(device)
        } else if let pair = IOBluetoothDevicePair(device: device) {
            pair.delegate = self
            self.pair = pair
            let result = pair.start()
            emit(result == kIOReturnSuccess ? .pairingRequestStarted : .pairingRequestFailed(status: result))
        } else {
            emit(.pairingUnavailable)
        }
    }

    func replyUserConfirmation(_ accepted: Bool) {
        pair?.replyUserConfirmation(accepted)
    }

    /// Packs up to 16 bytes into a `BluetoothPINCode` and answers the request.
    func replyPIN(_ bytes: [UInt8]) {
        guard let pair else { return }
        var pinCode = BluetoothPINCode()
        withUnsafeMutablePointer(to: &pinCode) { pointer in
            let raw = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: UInt8.self)
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            pair.replyPINCode(bytes.count, pinCode: pointer)
        }
    }

    // MARK: - Private

    private func openConnection(_ device: IOBluetoothDevice) {
        let result = device.openConnection()
        guard result == kIOReturnSuccess else {
            emit(.connectionFailed(status: result))
            return
        }
        emit(.connectionOpened(name: device.nameOrAddress))
        let sdpResult = device.performSDPQuery(self)
        if sdpResult != kIOReturnSuccess {
            emit(.sdpQueryKickFailed(status: sdpResult))
        }
    }

    private func openRFCOMM(device: IOBluetoothDevice, channelID: BluetoothRFCOMMChannelID) {
        var channel: IOBluetoothRFCOMMChannel?
        let result = device.openRFCOMMChannelSync(
            &channel,
            withChannelID: channelID,
            delegate: self
        )
        if result == kIOReturnSuccess, let channel {
            rfcommChannel = channel
            emit(.rfcommRequestOpened(channelID: channelID))
        } else {
            emit(.rfcommRequestFailed(channelID: channelID, status: result))
        }
    }

    private func emit(_ event: Event) {
        onEvent?(event)
    }

    static func hex(_ value: IOReturn) -> String {
        String(format: "%08X", UInt32(bitPattern: value))
    }
}

extension PencilClassicSession: @preconcurrency IOBluetoothDeviceInquiryDelegate {
    func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
        guard let device else { return }
        let address = device.addressString ?? "unknown"
        candidates[address] = device
        emit(.deviceFound(name: device.nameOrAddress ?? "", address: address))
    }

    func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
        emit(.inquiryFinished(error: error, aborted: aborted))
    }
}

extension PencilClassicSession: @preconcurrency IOBluetoothDevicePairDelegate {
    func devicePairingStarted(_ sender: Any!) {
        emit(.pairingBegan)
    }

    func devicePairingConnecting(_ sender: Any!) {
        emit(.pairingConnecting)
    }

    func devicePairingUserConfirmationRequest(_ sender: Any!, numericValue: BluetoothNumericValue) {
        emit(.pairingNeedsConfirmation(numericValue: numericValue))
    }

    func devicePairingPINCodeRequest(_ sender: Any!) {
        emit(.pairingNeedsPIN)
    }

    func devicePairingFinished(_ sender: Any!, error: IOReturn) {
        pair = nil
        if error == kIOReturnSuccess {
            emit(.pairingSucceeded)
            if let target {
                openConnection(target)
            }
        } else {
            emit(.pairingFailed(status: error))
        }
    }
}

extension PencilClassicSession {
    /// SDP completion callback (`performSDPQuery(self)` above). Parses the
    /// service records and opens the serial-port RFCOMM channel when present.
    @objc(sdpQueryComplete:status:)
    func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        if status != kIOReturnSuccess {
            emit(.sdpFailed(status: status))
            return
        }
        let serviceRecords = (device.services as? [IOBluetoothSDPServiceRecord]) ?? []
        let lines = serviceRecords.map { record -> String in
            let name = record.getServiceName() ?? "未命名服务"
            var rfcommID: BluetoothRFCOMMChannelID = 0
            var psm: BluetoothL2CAPPSM = 0
            let hasRFCOMM = record.getRFCOMMChannelID(&rfcommID) == kIOReturnSuccess
            let hasL2CAP = record.getL2CAPPSM(&psm) == kIOReturnSuccess
            var detail = name
            if hasRFCOMM { detail += " · RFCOMM \(rfcommID)" }
            if hasL2CAP { detail += " · L2CAP PSM \(psm)" }
            return detail
        }
        emit(.sdpServicesDiscovered(lines: lines))

        if let record = serviceRecords.first(where: { $0.matchesUUID16(Self.serialPortServiceUUID16) }) {
            guard let target = self.target else { return }
            var channelID: BluetoothRFCOMMChannelID = 0
            if record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess {
                openRFCOMM(device: target, channelID: channelID)
            } else {
                emit(.serialPortWithoutRFCOMM)
            }
        }
    }
}

extension PencilClassicSession: @preconcurrency IOBluetoothRFCOMMChannelDelegate {
    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        emit(error == kIOReturnSuccess ? .rfcommOpened : .rfcommOpenFailed(status: error))
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard dataPointer != nil, dataLength > 0 else { return }
        emit(.rfcommData(Data(bytes: dataPointer, count: dataLength)))
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        if self.rfcommChannel === rfcommChannel { self.rfcommChannel = nil }
        emit(.rfcommClosed)
    }
}
