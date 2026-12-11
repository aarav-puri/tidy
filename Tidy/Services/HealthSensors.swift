import Foundation
import Darwin
import IOKit

/// How hot the Mac is running, from macOS's own thermal state.
enum HeatLevel: Int, CaseIterable, Sendable {
    case normal, warm, hot, veryHot

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .normal
        case .fair: self = .warm
        case .serious: self = .hot
        case .critical: self = .veryHot
        @unknown default: self = .normal
        }
    }

    var title: String {
        switch self {
        case .normal: "Normal"
        case .warm: "Warm"
        case .hot: "Hot"
        case .veryHot: "Very hot"
        }
    }

    var explanation: String {
        switch self {
        case .normal: "macOS isn't slowing anything down."
        case .warm: "Slightly warm. Fans may speed up."
        case .hot: "macOS is slowing things down to cool off."
        case .veryHot: "macOS is slowing things down a lot. Close heavy apps and give it air."
        }
    }
}

struct BatteryInfo: Sendable, Equatable {
    /// Charge from 0 to 1.
    let charge: Double
    let isCharging: Bool
    let isPluggedIn: Bool
    let cycleCount: Int?
    /// Full charge capacity compared with the design capacity, from 0 to 1.
    let maximumCapacity: Double?

    var condition: String {
        guard let maximumCapacity else { return "Unknown" }
        return maximumCapacity >= 0.8 ? "Normal" : "Service recommended"
    }
}

/// Per-core load, network counters, battery and uptime. Holds previous
/// counters to compute deltas, so it is an actor.
actor HealthSensors {
    private let host = mach_host_self()
    private var lastCoreTicks: [(busy: UInt64, total: UInt64)] = []
    private var lastNetwork: (received: UInt64, sent: UInt64, date: Date)?

    /// The load of each logical core from 0 to 1, in the kernel's order.
    func coreLoads() -> [Double]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        var ticks: [(busy: UInt64, total: UInt64)] = []
        for core in 0..<Int(cpuCount) {
            let base = core * states
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            ticks.append((user + system + nice, user + system + nice + idle))
        }
        defer { lastCoreTicks = ticks }
        guard lastCoreTicks.count == ticks.count else { return nil }
        return zip(ticks, lastCoreTicks).map { now, before in
            let total = Double(now.total &- before.total)
            return total > 0 ? min(1, Double(now.busy &- before.busy) / total) : 0
        }
    }

    /// Bytes per second received and sent across all interfaces except loopback.
    func networkThroughput() -> (down: Double, up: Double)? {
        guard let current = Self.networkCounters() else { return nil }
        let now = Date.now
        defer { lastNetwork = (current.received, current.sent, now) }
        guard let last = lastNetwork else { return nil }
        let elapsed = now.timeIntervalSince(last.date)
        guard elapsed > 0 else { return nil }
        // A counter that went backwards (an interface went away) reads as zero.
        let down = current.received >= last.received ? Double(current.received - last.received) / elapsed : 0
        let up = current.sent >= last.sent ? Double(current.sent - last.sent) / elapsed : 0
        return (down, up)
    }

    private static func networkCounters() -> (received: UInt64, sent: UInt64)? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var received: UInt64 = 0, sent: UInt64 = 0
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  entry.ifa_flags & UInt32(IFF_UP) != 0,
                  let data = entry.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
            received += UInt64(data.pointee.ifi_ibytes)
            sent += UInt64(data.pointee.ifi_obytes)
        }
        return (received, sent)
    }

    /// The internal battery, or nil on Macs without one.
    func battery() -> BatteryInfo? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any],
              properties["BatteryInstalled"] as? Bool ?? true else { return nil }
        let data = properties["BatteryData"] as? [String: Any] ?? [:]
        func int(_ key: String) -> Int? {
            (properties[key] as? NSNumber)?.intValue ?? (data[key] as? NSNumber)?.intValue
        }
        guard let current = int("CurrentCapacity"), let max = int("MaxCapacity"), max > 0 else { return nil }
        var health: Double?
        if let design = int("DesignCapacity"), design > 0,
           let full = int("NominalChargeCapacity") ?? int("AppleRawMaxCapacity") ?? int("FullChargeCapacity") {
            health = min(1, Double(full) / Double(design))
        }
        return BatteryInfo(charge: min(1, Double(current) / Double(max)),
                           isCharging: properties["IsCharging"] as? Bool ?? false,
                           isPluggedIn: properties["ExternalConnected"] as? Bool ?? false,
                           cycleCount: int("CycleCount"),
                           maximumCapacity: health)
    }

    nonisolated static func bootDate() -> Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec))
    }

    /// Logical core counts by kind. On Apple silicon the kernel lists efficiency cores first.
    nonisolated static func coreLayout() -> (performance: Int, efficiency: Int)? {
        func value(_ name: String) -> Int? {
            var result: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &result, &size, nil, 0) == 0 ? Int(result) : nil
        }
        guard let p = value("hw.perflevel0.logicalcpu"), let e = value("hw.perflevel1.logicalcpu"), e > 0 else { return nil }
        return (p, e)
    }
}
