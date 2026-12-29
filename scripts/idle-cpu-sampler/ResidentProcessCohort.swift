import Darwin
import Foundation

struct PresentationProcessProbe {
    let processIDs: @Sendable () throws -> [pid_t]
    let residentBytes: @Sendable (pid_t) -> UInt64?
    let command: @Sendable (pid_t) -> String?

    static let live = PresentationProcessProbe(
        processIDs: { try PresentationProcessTable.processIDs() },
        residentBytes: { PresentationProcessTable.residentBytes(of: $0) },
        command: { PresentationProcessTable.command(of: $0) }
    )
}

/// Owns the evolving process cohort while discovery and high-frequency RSS
/// sampling run independently. Every mutable field is protected by `lock`.
final class PresentationProcessCohortRegistry: @unchecked Sendable {
    private struct State {
        var cohort: PresentationProcessCohortReceipt
        var activeProcesses: [pid_t: PresentationEngineProcess]
        var rejectedProcessIDs: Set<pid_t> = []
        var discoveryFailure: PresentationProcessSamplerError?
    }

    private let rootPID: pid_t
    private let baselineProcessIDs: Set<pid_t>
    private let probe: PresentationProcessProbe
    private let lock = NSLock()
    private var state: State

    init(
        rootPID: pid_t,
        baselineProcessIDs: Set<pid_t>,
        cohort: PresentationProcessCohortReceipt,
        probe: PresentationProcessProbe = .live
    ) throws {
        guard cohort.rootProcessID == rootPID,
              cohort.baselineEngineProcessIDs == baselineProcessIDs.sorted(),
              cohort.processes.contains(where: { $0.processID == rootPID })
        else { throw PresentationProcessSamplerError.invalidCohort }
        self.rootPID = rootPID
        self.baselineProcessIDs = baselineProcessIDs
        self.probe = probe
        state = State(
            cohort: cohort,
            activeProcesses: Dictionary(
                uniqueKeysWithValues: cohort.processes.map { ($0.processID, $0) }
            )
        )
    }

    var cohort: PresentationProcessCohortReceipt {
        lock.withLock { state.cohort }
    }

    var activeProcessIDs: [pid_t] {
        lock.withLock { state.activeProcesses.keys.sorted() }
    }

    func discoverProcesses() throws {
        let currentProcessIDs = try Set(probe.processIDs())
        let snapshot = lock.withLock {
            (
                active: Set(state.activeProcesses.keys),
                rejected: state.rejectedProcessIDs,
                known: Dictionary(
                    uniqueKeysWithValues: state.cohort.processes.map { ($0.processID, $0) }
                )
            )
        }
        let candidates = currentProcessIDs.subtracting(baselineProcessIDs)
            .subtracting(snapshot.active)
            .subtracting(snapshot.rejected)
            .subtracting([getpid()])
        var discovered: [PresentationEngineProcess] = []
        var rejected: Set<pid_t> = []
        for processID in candidates.sorted() {
            guard let command = probe.command(processID) else { continue }
            guard processID == rootPID
                || PresentationProcessTable.isPresentationEngine(command)
            else {
                rejected.insert(processID)
                continue
            }
            discovered.append(PresentationEngineProcess(
                processID: processID,
                command: command
            ))
        }

        lock.withLock {
            state.activeProcesses = state.activeProcesses.filter {
                currentProcessIDs.contains($0.key)
            }
            state.rejectedProcessIDs.formIntersection(currentProcessIDs)
            state.rejectedProcessIDs.formUnion(rejected)
            var known = snapshot.known
            for process in discovered {
                state.activeProcesses[process.processID] = process
                known[process.processID] = process
            }
            state.cohort = PresentationProcessCohortReceipt(
                rootProcessID: state.cohort.rootProcessID,
                baselineEngineProcessIDs: state.cohort.baselineEngineProcessIDs,
                processes: known.values.sorted { $0.processID < $1.processID },
                processScope: state.cohort.processScope
            )
        }
    }

    func retire(_ processIDs: [pid_t]) {
        lock.withLock {
            for processID in processIDs {
                state.activeProcesses.removeValue(forKey: processID)
            }
        }
    }

    func recordDiscoveryFailure() {
        lock.withLock { state.discoveryFailure = .processList }
    }

    func checkDiscoveryFailure() throws {
        if let failure = lock.withLock({ state.discoveryFailure }) {
            throw failure
        }
    }

    func residentBytes(of processID: pid_t) -> UInt64? {
        probe.residentBytes(processID)
    }
}

struct ContinuousResidentSampler {
    let rootPID: pid_t
    private let registry: PresentationProcessCohortRegistry

    init(
        rootPID: pid_t,
        baselineProcessIDs: Set<pid_t>,
        cohort: PresentationProcessCohortReceipt,
        probe: PresentationProcessProbe = .live
    ) throws {
        self.rootPID = rootPID
        registry = try PresentationProcessCohortRegistry(
            rootPID: rootPID,
            baselineProcessIDs: baselineProcessIDs,
            cohort: cohort,
            probe: probe
        )
    }

    var cohort: PresentationProcessCohortReceipt {
        registry.cohort
    }

    func discoverProcesses() throws {
        try registry.discoverProcesses()
    }

    func recordDiscoveryFailure() {
        registry.recordDiscoveryFailure()
    }

    func checkDiscoveryFailure() throws {
        try registry.checkDiscoveryFailure()
    }

    func sample() throws -> PresentationResidentSample {
        // A sample begun before a mount cannot serve as its post-mount boundary.
        let startedAt = DispatchTime.now().uptimeNanoseconds
        var residentBytes: UInt64 = 0
        var rootBytes: UInt64 = 0
        var sampledProcessIDs: [pid_t] = []
        var retiredProcessIDs: [pid_t] = []
        for processID in registry.activeProcessIDs {
            guard let bytes = registry.residentBytes(of: processID) else {
                retiredProcessIDs.append(processID)
                continue
            }
            if processID == rootPID { rootBytes = bytes }
            residentBytes += bytes
            sampledProcessIDs.append(processID)
        }
        registry.retire(retiredProcessIDs)
        guard sampledProcessIDs.contains(rootPID) else {
            throw PresentationProcessSamplerError.processExited
        }
        return PresentationResidentSample(
            uptimeNanoseconds: startedAt,
            residentBytes: residentBytes,
            rootResidentBytes: rootBytes,
            candidateEngineResidentBytes: residentBytes - rootBytes,
            processIDs: sampledProcessIDs
        )
    }
}
