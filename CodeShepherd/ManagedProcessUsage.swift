import Darwin
import Foundation

struct ManagedProcessIdentity: Hashable, Sendable {
    let pid: pid_t
    let startedSeconds: UInt64
    let startedMicroseconds: UInt64
}

struct ManagedProcessUsage: Sendable {
    struct Process: Identifiable, Sendable {
        let id: ManagedProcessIdentity
        let name: String
        let depth: Int
        let cpuNanoseconds: UInt64
        let residentBytes: UInt64

        func cpuShare(since previous: Process?, elapsed: UInt64) -> Double? {
            guard let previous, previous.id == id, cpuNanoseconds >= previous.cpuNanoseconds, elapsed > 0 else { return nil }
            return Double(cpuNanoseconds - previous.cpuNanoseconds) / Double(elapsed)
        }
    }

    let time: UInt64
    let processes: [Process]
    let incomplete: Bool

    static func ownedRoot(pid: pid_t) -> ManagedProcessIdentity? {
        information(pid: pid, expectedParent: getpid())?.identity
    }

    private struct ProcessInfo {
        let identity: ManagedProcessIdentity
        let parent: pid_t
        let name: String
        let cpuNanoseconds: UInt64
        let residentBytes: UInt64
    }

    private static func information(pid: pid_t, expectedParent: pid_t) -> ProcessInfo? {
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout<proc_taskallinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size,
              info.pbsd.pbi_ppid == UInt32(expectedParent) else { return nil }
        let identity = ManagedProcessIdentity(pid: pid, startedSeconds: info.pbsd.pbi_start_tvsec,
                                              startedMicroseconds: info.pbsd.pbi_start_tvusec)
        let (cpu, overflow) = info.ptinfo.pti_total_user.addingReportingOverflow(info.ptinfo.pti_total_system)
        guard !overflow else { return nil }
        let name = withUnsafeBytes(of: &info.pbsd.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ProcessInfo(identity: identity, parent: expectedParent, name: name.isEmpty ? "Process" : name,
                           cpuNanoseconds: cpu, residentBytes: info.ptinfo.pti_resident_size)
    }

    fileprivate static func snapshot(root: ManagedProcessIdentity) -> ManagedProcessUsage? {
        guard let first = information(pid: root.pid, expectedParent: getpid()), first.identity == root else { return nil }
        let time = DispatchTime.now().uptimeNanoseconds
        var incomplete = false
        var seen: Set<ManagedProcessIdentity> = []
        var processes: [Process] = []
        var pending = [(info: first, depth: 0)]
        while !Task.isCancelled, let (info, depth) = pending.popLast() {
            guard seen.insert(info.identity).inserted else { continue }
            processes.append(Process(id: info.identity, name: info.name, depth: depth,
                                     cpuNanoseconds: info.cpuNanoseconds, residentBytes: info.residentBytes))
            guard let children = children(of: info.identity.pid) else { incomplete = true; continue }
            if children.isEmpty { continue }
            var next: [ProcessInfo] = []
            for pid in children.sorted(by: >) {
                if let child = information(pid: pid, expectedParent: info.identity.pid) {
                    next.append(child)
                } else {
                    incomplete = true
                }
            }
            guard information(pid: info.identity.pid, expectedParent: info.parent)?.identity == info.identity else {
                incomplete = true
                continue
            }
            pending.append(contentsOf: next.map { ($0, depth + 1) })
        }
        guard !Task.isCancelled, ownedRoot(pid: root.pid) == root else { return nil }
        return ManagedProcessUsage(time: time, processes: processes, incomplete: incomplete)
    }

    private static func children(of parent: pid_t) -> [pid_t]? {
        // A nil buffer returns a system-wide sizing hint. Most managed processes have few children.
        var capacity = 16
        while !Task.isCancelled {
            var pids = [pid_t](repeating: 0, count: capacity)
            let count = pids.withUnsafeMutableBytes {
                proc_listchildpids(parent, $0.baseAddress, Int32($0.count))
            }
            guard count >= 0 else { return nil }
            if count < capacity { return Array(pids.prefix(Int(count))) }
            let hint = Int(proc_listchildpids(parent, nil, 0))
            capacity = max(capacity * 2, hint)
        }
        return nil
    }
}

actor ManagedProcessSampler {
    func sample(root: ManagedProcessIdentity) -> ManagedProcessUsage? {
        ManagedProcessUsage.snapshot(root: root)
    }
}
