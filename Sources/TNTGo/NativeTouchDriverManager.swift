import AppKit
import CoreFoundation
import Foundation
import IOKit
import SystemExtensions
import TNTCore
import TNTGoRingC

@MainActor
final class NativeTouchDriverManager: NSObject, OSSystemExtensionRequestDelegate {
    enum Runtime: Equatable {
        case unavailable(String)
        case inactive
        case hoverFilterActive
        case active(displayUUID: String?)
    }

    enum Operation: Equatable {
        case enable
        case disable

        var title: String { self == .enable ? "启用" : "停用" }
    }

    enum RequestStatus: Equatable {
        case pending(Operation)
        case awaitingApproval(Operation)
        case restartRequired(Operation)
        case failed(Operation, String)
    }

    struct State: Equatable {
        var runtime: Runtime = .inactive
        var request: RequestStatus?
    }

    static let extensionIdentifier = "dev.tntgo.mac.touchdriver"

    var onChange: (State) -> Void = { _ in }
    private(set) var state = State() {
        didSet {
            if oldValue != state { onChange(state) }
        }
    }

    var isActive: Bool {
        if case .active = state.runtime { return true }
        return false
    }

    var displayUUID: String? {
        guard case .active(let uuid) = state.runtime else { return nil }
        return uuid
    }

    var hasLoadedDriver: Bool { isActive || state.runtime == .hoverFilterActive }
    var isBusy: Bool { pendingRequest != nil }
    var needsUserApproval: Bool {
        if case .awaitingApproval = state.request { return true }
        return false
    }

    var canManageDriver: Bool { hasLoadedDriver || embeddedExtensionURL != nil }

    var actionTitle: String {
        guard hasLoadedDriver else { return "安装并启用" }
        guard embeddedExtensionURL != nil else { return "在系统设置中停用" }
        return state.runtime == .hoverFilterActive ? "更新驱动" : "停用"
    }

    var statusText: String {
        switch state.request {
        case .pending(let operation): return "正在\(operation.title)"
        case .awaitingApproval: return "等待批准"
        case .restartRequired: return "等待重启"
        case .failed(let operation, _): return "\(operation.title)失败"
        case nil: break
        }
        switch state.runtime {
        case .unavailable: return "不可用"
        case .inactive: return "未启用"
        case .hoverFilterActive: return "原生触屏未运行"
        case .active: return "原生运行中"
        }
    }

    var detailText: String {
        switch state.request {
        case .pending(let operation):
            return "正在\(operation.title)系统扩展"
        case .awaitingApproval(let operation):
            return "请在系统设置中确认\(operation.title)驱动程序扩展"
        case .restartRequired(let operation):
            return "重启 Mac 后将完成\(operation.title)"
        case .failed(_, let reason):
            return reason
        case nil: break
        }
        if hasLoadedDriver, embeddedExtensionURL == nil {
            return "当前应用未包含驱动，可前往系统设置停用已加载的驱动"
        }
        switch state.runtime {
        case .unavailable(let reason):
            return reason
        case .inactive:
            return "安装并启用驱动后可使用原生触屏"
        case .hoverFilterActive:
            return "更新驱动并重新连接后可启用原生触屏"
        case .active:
            return "正在使用原生直接触控"
        }
    }

    private var embeddedExtensionURL: URL? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions/\(Self.extensionIdentifier).dext")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private var embeddedBundleVersion: String? {
        guard let url = embeddedExtensionURL else { return nil }
        // DriverKit packages produced by the local build script keep Info.plist
        // at the .dext root. Accept both layouts so version replacement cannot
        // silently stop working on future Xcode output.
        for relativePath in ["Info.plist", "Contents/Info.plist"] {
            let infoURL = url.appendingPathComponent(relativePath)
            if let info = NSDictionary(contentsOf: infoURL),
               let version = info["CFBundleVersion"] as? String {
                return version
            }
        }
        return nil
    }

    private var didCheckInstalledVersion = false
    private var versionRequest: OSSystemExtensionRequest?
    private var pendingRequest: (request: OSSystemExtensionRequest, operation: Operation)?
    private var panelServiceID: UInt64?
    private var panelConnection: io_connect_t = IO_OBJECT_NULL
    private var lastPanelRegions: Data?

    override init() {
        super.init()
        refresh()
    }

    func refresh() {
        let loadedServices = Self.loadedServices()
        let directTouch = loadedServices.first { $0.displayUUID != nil }
        if panelServiceID != directTouch?.id {
            closePanelRouting()
            panelServiceID = directTouch?.id
        }
        if let directTouch {
            state.runtime = .active(displayUUID: directTouch.displayUUID)
            checkInstalledVersionIfNeeded()
            return
        }
        if !loadedServices.isEmpty {
            state.runtime = .hoverFilterActive
            checkInstalledVersionIfNeeded()
            return
        }
        guard embeddedExtensionURL != nil else {
            state.runtime = .unavailable("当前构建未包含原生触屏驱动")
            return
        }
        state.runtime = .inactive
    }

    func updatePanelRouting(panels: [VirtualPanelFrame], display: DisplayInfo?) {
        guard let trackpad = panels.first(where: { $0.kind == .trackpad }), let display,
              !display.bounds.isEmpty, let serviceID = panelServiceID else {
            closePanelRouting()
            return
        }

        let bounds = display.bounds
        func normalized(_ frame: CGRect) -> TNTGoTouchPanelRect {
            TNTGoTouchPanelRect(
                minX: (frame.minX - bounds.minX) / bounds.width,
                minY: (frame.minY - bounds.minY) / bounds.height,
                maxX: (frame.maxX - bounds.minX) / bounds.width,
                maxY: (frame.maxY - bounds.minY) / bounds.height
            )
        }
        let radius = min(trackpad.frame.width, trackpad.frame.height) / 2 + VirtualTrackpadLayout.touchHitSlop
        let hitEllipse = CGRect(
            x: trackpad.frame.midX - radius, y: trackpad.frame.midY - radius,
            width: 2 * radius, height: 2 * radius
        )
        let keyboard = panels.first { $0.kind == .keyboard }
        let rotation = Int32(display.rotation.rounded()) % 360
        var regions = TNTGoTouchPanelRegions(
            trackpad: normalized(trackpad.frame),
            trackpadHitEllipse: normalized(hitEllipse),
            keyboard: keyboard.map { normalized($0.frame) } ?? TNTGoTouchPanelRect(),
            rotation: rotation,
            keyboardOnTop: panels.last?.kind == .keyboard ? 1 : 0
        )
        let data = withUnsafeBytes(of: &regions) { Data($0) }
        guard lastPanelRegions != data else { return }

        if panelConnection == IO_OBJECT_NULL {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(serviceID))
            guard service != IO_OBJECT_NULL else { return }
            defer { IOObjectRelease(service) }
            var connection: io_connect_t = IO_OBJECT_NULL
            guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return }
            panelConnection = connection
        }
        let result = data.withUnsafeBytes {
            IOConnectCallStructMethod(panelConnection, UInt32(TNTGoSetTouchPanelRegions), $0.baseAddress, $0.count, nil, nil)
        }
        if result == KERN_SUCCESS {
            lastPanelRegions = data
        } else {
            closePanelRouting()
        }
    }

    func closePanelRouting() {
        if panelConnection != IO_OBJECT_NULL { IOServiceClose(panelConnection) }
        panelConnection = IO_OBJECT_NULL
        lastPanelRegions = nil
    }

    func performAction() {
        setEnabled(!isActive && embeddedExtensionURL != nil)
    }

    func setEnabled(_ enabled: Bool) {
        guard !isBusy else { return }
        guard embeddedExtensionURL != nil else {
            if !enabled, hasLoadedDriver { openDriverSettings() }
            return
        }
        versionRequest = nil
        startRequest(enabled ? .enable : .disable)
    }

    private func startRequest(_ operation: Operation) {
        let request: OSSystemExtensionRequest
        switch operation {
        case .enable:
            request = .activationRequest(forExtensionWithIdentifier: Self.extensionIdentifier, queue: .main)
        case .disable:
            request = .deactivationRequest(forExtensionWithIdentifier: Self.extensionIdentifier, queue: .main)
        }
        pendingRequest = (request, operation)
        state.request = .pending(operation)
        submit(request)
    }

    private func submit(_ request: OSSystemExtensionRequest) {
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in
            guard let pending = self.pendingRequest, pending.request === request else { return }
            self.state.request = .awaitingApproval(pending.operation)
            self.openDriverSettings()
        }
    }

    /// macOS owns the actual approval UI for a locally signed DriverKit
    /// extension. It may only publish `activated waiting for user` without
    /// showing a modal alert, so take the user directly to the relevant System
    /// Settings page and keep an explicit button in the touch settings page.
    func openApprovalSettings() {
        guard needsUserApproval else { return }
        openDriverSettings()
    }

    private func openDriverSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?extension-points",
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
        ]
        for string in urls {
            guard let url = URL(string: string) else { continue }
            if NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension extension: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        foundProperties properties: [OSSystemExtensionProperties]
    ) {
        Task { @MainActor in
            guard self.versionRequest === request else { return }
            self.versionRequest = nil
            self.handleInstalledProperties(properties)
        }
    }

    /// App and dext are deployed together. The system extension keeps running
    /// its previously installed binary across app-only rebuilds, so an active
    /// v14 driver can silently outlive a v15 app. Compare the installed bundle
    /// version and ask SystemExtensions to replace it before reporting the
    /// driver active.
    private func checkInstalledVersionIfNeeded() {
        guard !didCheckInstalledVersion, embeddedExtensionURL != nil else { return }
        didCheckInstalledVersion = true
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: Self.extensionIdentifier, queue: .main)
        versionRequest = request
        submit(request)
    }

    private func handleInstalledProperties(_ properties: [OSSystemExtensionProperties]) {
        guard pendingRequest == nil,
              let installed = properties.first(where: { $0.isEnabled && !$0.isUninstalling }),
              let embeddedBundleVersion,
              installed.bundleVersion.compare(embeddedBundleVersion, options: .numeric) == .orderedAscending else { return }

        startRequest(.enable)
    }

    nonisolated func request(
        _ request: OSSystemExtensionRequest,
        didFinishWithResult result: OSSystemExtensionRequest.Result
    ) {
        Task { @MainActor in
            guard let pending = self.pendingRequest, pending.request === request else { return }
            self.pendingRequest = nil
            self.state.request = result == .willCompleteAfterReboot ? .restartRequired(pending.operation) : nil
            self.refresh()
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in
            if self.versionRequest === request { self.versionRequest = nil }
            guard let pending = self.pendingRequest, pending.request === request else { return }
            self.pendingRequest = nil
            self.state.request = .failed(pending.operation, Self.detail(for: error, operation: pending.operation))
            self.refresh()
        }
    }

    private static func detail(for error: Error, operation: Operation) -> String {
        let error = error as NSError
        guard error.domain == OSSystemExtensionErrorDomain else { return error.localizedDescription }
        switch OSSystemExtensionError.Code(rawValue: error.code) {
        case .missingEntitlement, .extensionNotFound:
            return "请从「应用程序」文件夹打开包含原生驱动的 TNT go 版本后重试"
        case .unsupportedParentBundleLocation:
            return "请将 TNT Go.app 移到「应用程序」文件夹，打开后再\(operation.title)"
        default:
            return "macOS 拒绝\(operation.title)驱动（错误 \(error.code)）\n\(error.localizedDescription)"
        }
    }

    private static func loadedServices() -> [(id: UInt64, displayUUID: String?)] {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("AppleUserHIDEventService"), &iterator
        ) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var result: [(id: UInt64, displayUUID: String?)] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == IO_OBJECT_NULL { break }
            defer { IOObjectRelease(service) }
            guard let userClass = IORegistryEntryCreateCFProperty(
                service, "IOUserClass" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? String,
                userClass == "TNTGoTouchDriver",
                let vendorID = IORegistryEntryCreateCFProperty(
                    service, "VendorID" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? NSNumber,
                vendorID.uint32Value == 0x31CE,
                let productID = IORegistryEntryCreateCFProperty(
                    service, "ProductID" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? NSNumber,
                productID.uint32Value == 0x5101
            else { continue }
            let uuid = IORegistryEntryCreateCFProperty(
                service, "displayUUID" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? String
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
            result.append((id, uuid))
        }
        return result
    }
}
