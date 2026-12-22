import Darwin
import Foundation
import IOKit.ps

/// The Mac's own counters, from Mach, sysctl and libproc: the numbers vm_stat, ps, netstat and pmset print,
/// without starting any of them.
public struct MacReadings: SystemReadings {
    public init() {}

    public func memory() -> MemoryReading {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        if result != KERN_SUCCESS { vm = vm_statistics64() }
        return MemoryReading(total: number("hw.memsize", UInt64.self).map(Int.init) ?? 0, pageSize: Int(getpagesize()), freePages: Int(vm.free_count),
                             inactivePages: Int(vm.inactive_count), compressorPages: Int(vm.compressor_page_count),
                             originalPages: Int(vm.total_uncompressed_pages_in_compressor))
    }

    public func swap() -> SwapReading {
        let usage = number("vm.swapusage", xsw_usage.self)
        return SwapReading(total: Int(usage?.xsu_total ?? 0), used: Int(usage?.xsu_used ?? 0))
    }

    public func pressure() -> MemoryLevel? {
        number("kern.memorystatus_vm_pressure_level", Int32.self).flatMap { MemoryLevel(pressure: Int($0)) }
    }

    private func number<T: BitwiseCopyable>(_ name: String, _ type: T.Type) -> T? {
        withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { value in
            var size = MemoryLayout<T>.size
            return sysctlbyname(name, value.baseAddress, &size, nil, 0) == 0 && size == MemoryLayout<T>.size ? value[0] : nil
        }
    }

    /// Every process, for the chain of parents. Size and command are read only for this user's own: macOS
    /// gives no others, and no others are ever listed.
    public func processes() -> [ProcessReading] {
        let me = getuid()
        let arguments = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16)
        defer { arguments.deallocate() }
        return table().map { info in
            let pid = info.kp_proc.p_pid, user = info.kp_eproc.e_ucred.cr_uid
            var bytes = 0, command: String?
            if user == me {
                var task = proc_taskinfo()
                let size = Int32(MemoryLayout<proc_taskinfo>.size)
                if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size { bytes = Int(task.pti_resident_size) }
                var mib = [CTL_KERN, KERN_PROCARGS2, pid], length = arguments.count
                if sysctl(&mib, 3, arguments.baseAddress, &length, nil, 0) == 0 {
                    command = Self.firstArgument(UnsafeRawBufferPointer(rebasing: arguments[..<length]))
                }
            }
            let started = info.kp_proc.p_un.__p_starttime
            return ProcessReading(pid: pid, parent: info.kp_eproc.e_ppid, user: user, bytes: bytes,
                                  start: "\(started.tv_sec).\(started.tv_usec)", command: command ?? "(\(Self.shortName(info)))")
        }
    }

    private func table() -> [kinfo_proc] {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        for _ in 0..<4 {
            var size = 0
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [] }
            let room = size / MemoryLayout<kinfo_proc>.stride + 32 // processes may start in between
            var done = false
            let list = [kinfo_proc](unsafeUninitializedCapacity: room) { buffer, count in
                size = room * MemoryLayout<kinfo_proc>.stride
                done = sysctl(&mib, 3, buffer.baseAddress, &size, nil, 0) == 0
                count = done ? size / MemoryLayout<kinfo_proc>.stride : 0
            }
            if done { return list }
        }
        return []
    }

    private static func shortName(_ info: kinfo_proc) -> String {
        withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The first argument in what KERN_PROCARGS2 gives: a count, the program's path, zeros, the arguments.
    static func firstArgument(_ raw: UnsafeRawBufferPointer) -> String? {
        guard raw.count > 4, raw.loadUnaligned(as: Int32.self) > 0 else { return nil }
        let afterPath = raw[4...].drop { $0 != 0 }.drop { $0 == 0 }
        let first = afterPath.prefix { $0 != 0 }
        return first.isEmpty ? nil : String(decoding: first, as: UTF8.self)
    }

    public func bundleIdentifier(ofApp path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return GuardSettings.isValidID(id) ? id : nil
    }

    public func processor() -> ProcessorTimes? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cores: natural_t = 0, count: mach_msg_type_number_t = 0, info: processor_info_array_t?
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) == KERN_SUCCESS, let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.size)) }
        var times = ProcessorTimes(idle: 0, total: 0)
        for i in 0..<Int(count) {
            let ticks = Int(UInt32(bitPattern: info[i]))
            times.total += ticks
            if i % Int(CPU_STATE_MAX) == Int(CPU_STATE_IDLE) { times.idle += ticks }
        }
        return times
    }

    /// macOS gives an ordinary program these totals modulo 4 GB, so a rate is unknown for one read when they wrap.
    public func network() -> NetworkCounters? {
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0 else { return nil }
        size += 4096
        let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        guard sysctl(&mib, 6, raw.baseAddress, &size, nil, 0) == 0 else { return nil }
        var links: [(name: String, received: Int, sent: Int)] = [], at = 0
        while at + MemoryLayout<if_msghdr>.size <= size {
            let head = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr.self)
            guard head.ifm_msglen > 0 else { break }
            if Int32(head.ifm_type) == RTM_IFINFO2, at + MemoryLayout<if_msghdr2>.size <= size {
                let link = raw.loadUnaligned(fromByteOffset: at, as: if_msghdr2.self)
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                if if_indextoname(UInt32(link.ifm_index), &name) != nil {
                    links.append((String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self),
                                  Int(clamping: link.ifm_data.ifi_ibytes), Int(clamping: link.ifm_data.ifi_obytes)))
                }
            }
            at += Int(head.ifm_msglen)
        }
        return NetworkCounters(links: links)
    }

    public func battery() -> BatteryReading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let onPower = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSACPowerValue
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, let now = d[kIOPSCurrentCapacityKey] as? Int else { continue }
            let full = d[kIOPSMaxCapacityKey] as? Int ?? 100, charging = d[kIOPSIsChargingKey] as? Bool ?? false
            return BatteryReading(percent: full > 0 ? Words.percent(Double(now) / Double(full)) : now, charging: charging, onPower: onPower,
                                  minutes: d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? 0)
        }
        return nil
    }

    public func disk(at path: String) -> DiskReading? {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return nil }
        return DiskReading(total: Int(s.f_blocks) * Int(s.f_bsize), free: Int(s.f_bavail) * Int(s.f_bsize))
    }
}
