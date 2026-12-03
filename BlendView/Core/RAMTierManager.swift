import Foundation
import UIKit
import Combine
import Darwin

/// Explicit 2-tier RAM classification: `<= 4 GB RAM` vs `> 4 GB RAM`.
enum RAMTier: String, CaseIterable, Identifiable, Codable {
    case fourGB = "4gb"
    case overFourGB = "over4gb"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fourGB: return "4 GB RAM Tier"
        case .overFourGB: return "> 4 GB RAM Tier"
        }
    }

    var shortBadge: String {
        switch self {
        case .fourGB: return "4 GB Tier"
        case .overFourGB: return "> 4 GB Tier"
        }
    }

    /// Hard active memory budget (in MB) before triggering warnings or fallback.
    var safeMemoryCapMB: Int {
        switch self {
        case .fourGB: return 1800
        case .overFourGB: return 4500
        }
    }

    /// Soft warning triangle count.
    var softTriangleWarning: Int {
        switch self {
        case .fourGB: return 500_000
        case .overFourGB: return 5_000_000
        }
    }

    /// Maximum triangles streamed to GPU before capping remaining objects.
    var maxTriangles: Int {
        switch self {
        case .fourGB: return 1_500_000
        case .overFourGB: return 12_000_000
        }
    }

    /// Max decoded packed texture dimension (pixels).
    var defaultMaxTextureSize: Int {
        switch self {
        case .fourGB: return 1024
        case .overFourGB: return 2048
        }
    }

    /// File size threshold (MB) above which 4 GB tier automatically skips packed textures.
    var geometryOnlyThresholdMB: Int {
        switch self {
        case .fourGB: return 250
        case .overFourGB: return 1500
        }
    }

    var defaultMSAA: Int {
        switch self {
        case .fourGB: return 2
        case .overFourGB: return 4
        }
    }

    var defaultFPS: Int {
        switch self {
        case .fourGB: return 60
        case .overFourGB: return 120
        }
    }
}

enum RAMProfileSelection: String, CaseIterable, Identifiable, Codable {
    case auto = "auto"
    case fourGB = "4gb"
    case overFourGB = "over4gb"

    var id: String { rawValue }
}

final class RAMTierManager: ObservableObject {
    static let shared = RAMTierManager()

    let physicalMemoryBytes: UInt64
    let physicalMemoryGB: Double
    let detectedTier: RAMTier

    @Published var usedMemoryMB: Int = 0
    @Published var availableHeadroomMB: Int = 0
    @Published var didReceiveMemoryPressure: Bool = false
    @Published var pressureNotice: String?

    private var timer: Timer?
    private var memoryObserver: NSObjectProtocol?

    /// Fired when iPadOS sends a memory warning so the renderer can evict PBR textures.
    let memoryWarningPublisher = PassthroughSubject<Void, Never>()

    private init() {
        let bytes = ProcessInfo.processInfo.physicalMemory
        self.physicalMemoryBytes = bytes
        self.physicalMemoryGB = Double(bytes) / 1_073_741_824.0
        // Devices with <= 4.5 GB physical RAM (e.g. A15 iPad mini 6, iPad 10th gen)
        self.detectedTier = (physicalMemoryGB <= 4.5) ? .fourGB : .overFourGB

        refreshMetrics()
        startMonitoring()
    }

    deinit {
        timer?.invalidate()
        if let obs = memoryObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func activeTier(for selection: RAMProfileSelection) -> RAMTier {
        switch selection {
        case .auto: return detectedTier
        case .fourGB: return .fourGB
        case .overFourGB: return .overFourGB
        }
    }

    func dynamicSafeCapMB(for tier: RAMTier) -> Int {
        switch tier {
        case .fourGB:
            return 1800
        case .overFourGB:
            // Scale smoothly for 6 GB, 8 GB, and 16 GB M-series iPads
            let dynamic = Int(physicalMemoryGB * 1024.0 * 0.58)
            return max(3600, min(10_240, dynamic))
        }
    }

    private func startMonitoring() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refreshMetrics()
        }

        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.didReceiveMemoryPressure = true
            self.pressureNotice = "iPadOS memory warning received — switched to Solid MatCap & evicted PBR textures."
            self.memoryWarningPublisher.send()
            self.refreshMetrics()
        }
    }

    func refreshMetrics() {
        let usedBytes = Self.currentPhysicalFootprint()
        let availBytes = os_proc_available_memory()
        DispatchQueue.main.async {
            self.usedMemoryMB = Int(usedBytes / (1024 * 1024))
            self.availableHeadroomMB = Int(availBytes / (1024 * 1024))
        }
    }

    /// Reads exact `phys_footprint` via Mach `task_vm_info` (the metric iPadOS Jetsam evaluates).
    static func currentPhysicalFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return info.phys_footprint
    }
}
