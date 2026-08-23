import Darwin
import Foundation

struct PresentationEngineProcess: Codable, Equatable {
    let processID: Int32
    let command: String
}

struct PresentationProcessCohortReceipt: Codable, Equatable {
    let rootProcessID: Int32
    let baselineEngineProcessIDs: [Int32]
    let processes: [PresentationEngineProcess]
    let processScope: String
}

struct PresentationResidentSample: Codable, Equatable {
    let uptimeNanoseconds: UInt64
    let residentBytes: UInt64
    let processIDs: [Int32]
}

struct PresentationProcessRow {
    let processID: pid_t
    let residentBytes: UInt64
    let command: String
}

enum PresentationProcessTable {
    static func processIDs() throws -> [pid_t] {
        let requiredCount = proc_listallpids(nil, 0)
        guard requiredCount > 0 else { throw PresentationProcessSamplerError.processList }
        var processIDs = [pid_t](repeating: 0, count: Int(requiredCount) + 64)
        let byteCount = Int32(processIDs.count * MemoryLayout<pid_t>.stride)
        let populatedCount = processIDs.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, byteCount)
        }
        guard populatedCount > 0 else { throw PresentationProcessSamplerError.processList }
        return processIDs.prefix(Int(populatedCount)).filter { $0 > 0 }
    }

    static func rows() throws -> [PresentationProcessRow] {
        try processIDs().compactMap { processID in
            guard let residentBytes = residentBytes(of: processID),
                  let command = command(of: processID)
            else { return nil }
            return PresentationProcessRow(
                processID: processID,
                residentBytes: residentBytes,
                command: command
            )
        }
    }

    static func residentBytes(of processID: pid_t) -> UInt64? {
        var taskInfo = proc_taskinfo()
        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        let result = withUnsafeMutablePointer(to: &taskInfo) { pointer in
            proc_pidinfo(processID, PROC_PIDTASKINFO, 0, pointer, taskInfoSize)
        }
        return result == taskInfoSize ? taskInfo.pti_resident_size : nil
    }

    static func command(of processID: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = path.withUnsafeMutableBytes { buffer in
            proc_pidpath(processID, buffer.baseAddress, UInt32(buffer.count))
        }
        return length > 0 ? String(cString: path) : nil
    }

    static func isPresentationEngine(_ command: String) -> Bool {
        [
            "WebKit",
            "VTDecoder",
            "VideoToolbox",
            "MediaToolbox",
            "CoreMedia",
            "QuickLook",
            "quicklook",
        ].contains { command.localizedCaseInsensitiveContains($0) }
    }
}
