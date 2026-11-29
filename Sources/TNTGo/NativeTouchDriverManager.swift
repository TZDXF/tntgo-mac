import CoreFoundation
import Foundation
import IOKit
import SystemExtensions

@MainActor
final class NativeTouchDriverManager: NSObject, OSSystemExtensionRequestDelegate {
    enum State: Equatable {
        case unavailable(String)
        case inactive
        case hoverFilterActive
        case activating
        case awaitingApproval
        case active(displayUUID: String?)
        case failed(String)
    }

    static let extensionIdentifier = "dev.tntgo.mac.touchdriver"

    var onChange: (State) -> Void = { _ in }
    private(set) var state: State = .inactive {
        didSet {
            if oldValue != state { onChange(state) }
        }
    }

    var isActive: Bool {
        if case .active = state { return true }
        return false
    }

    var isBusy: Bool {
        state == .activating || state == .awaitingApproval
    }

    var canRequestActivation: Bool {
        if isActive { return true }
        guard #available(macOS 27.0, *), embeddedExtensionURL != nil else { return false }
        return true
    }

    var statusText: String {
        switch state {
        case .unavailable: return "不可用"
        case .inactive: return "未启用"
        case .hoverFilterActive: return "兼容驱动运行中"
        case .activating: return "正在安装"
        case .awaitingApproval: return "等待批准"
        case .active: return "原生运行中"
        case .failed: return "启用失败"
        }
    }

    var detailText: String {
        switch state {
        case .unavailable(let reason), .failed(let reason):
            return reason
        case .inactive:
            return "启用后由 macOS 直接处理触屏，兼容模式手势设置暂不生效"
        case .hoverFilterActive:
            return "当前加载的是输入过滤驱动；安装更新并重新插拔 TNT go 后可启用原生直接触控"
        case .activating:
            return "正在提交 DriverKit 系统扩展请求"
        case .awaitingApproval:
            return "请在系统设置 → 通用 → 登录项与扩展中允许驱动程序扩展"
        case .active:
            return "macOS 正在向支持的应用提供原生直接触控"
        }
    }

    private var embeddedExtensionURL: URL? {
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions/\(Self.extensionIdentifier).dext")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    override init() {
        super.init()
        refresh()
    }

    func refresh() {
        let loadedServices = Self.loadedDisplayUUIDs()
        if let uuid = loadedServices.compactMap({ $0 }).first {
            state = .active(displayUUID: uuid)
            return
        }
        if !loadedServices.isEmpty {
            state = .hoverFilterActive
            return
        }
        guard #available(macOS 27.0, *) else {
            state = .unavailable("原生触屏需要 macOS 27 或更高版本")
            return
        }
        guard embeddedExtensionURL != nil else {
            state = .unavailable("当前构建未包含原生触屏驱动")
            return
        }
        if case .failed = state { return }
        if !isBusy { state = .inactive }
    }

    func setEnabled(_ enabled: Bool) {
        guard #available(macOS 27.0, *) else {
            state = .unavailable("原生触屏需要 macOS 27 或更高版本")
            return
        }
        if !enabled {
            submit(.deactivationRequest(
                forExtensionWithIdentifier: Self.extensionIdentifier, queue: .main))
            return
        }
        guard embeddedExtensionURL != nil else {
            state = .unavailable("当前构建未包含原生触屏驱动")
            return
        }
        state = .activating
        submit(.activationRequest(
            forExtensionWithIdentifier: Self.extensionIdentifier, queue: .main))
    }

    private func submit(_ request: OSSystemExtensionRequest) {
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in self.state = .awaitingApproval }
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
        didFinishWithResult result: OSSystemExtensionRequest.Result
    ) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in self.state = .failed(error.localizedDescription) }
    }

    private static func loadedDisplayUUIDs() -> [String?] {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("AppleUserHIDEventService"), &iterator
        ) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var result: [String?] = []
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
            result.append(uuid)
        }
        return result
    }
}
