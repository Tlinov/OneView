import Foundation

/// The capability-shaped wire contract used by the release profiler. One
/// canonical random namespace pairs one profiler process with one application
/// process, and the versioned codecs admit exact messages for that run.
enum PresentationTraceWireProtocol {
    static let channelArgument = "--oneview-presentation-trace-channel"
    static let fileArgument = "--oneview-presentation-trace-file"

    enum Command: String {
        case ready
        case next
        case previous
        case pause
        case beginMeasurement
        case endMeasurement
    }

    enum Acknowledgement: String, Equatable {
        case mounted
        case applied
        case busy
        case unavailable
    }

    enum Family: String, CaseIterable, Equatable {
        case raster
        case pdf
        case svg
        case video
        case text
        case systemPreview
    }

    struct Request: Equatable {
        let id: UUID
        let command: Command
    }

    struct Response: Equatable {
        let requestID: UUID
        let acknowledgement: Acknowledgement
        let family: Family?

        init(
            requestID: UUID,
            acknowledgement: Acknowledgement,
            family: Family? = nil
        ) {
            self.requestID = requestID
            self.acknowledgement = acknowledgement
            self.family = family
        }
    }

    static func canonicalNamespace(_ rawValue: String) -> String? {
        guard let value = UUID(uuidString: rawValue),
              value.uuidString.lowercased() == rawValue.lowercased()
        else { return nil }
        return value.uuidString.lowercased()
    }

    static func encode(_ request: Request) -> String {
        "v1|\(request.command.rawValue)|\(request.id.uuidString.lowercased())"
    }

    static func decodeRequest(_ payload: String?) -> Request? {
        guard let payload else { return nil }
        let fields = payload.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 3,
              fields[0] == "v1",
              let command = Command(rawValue: String(fields[1])),
              let id = exactUUID(String(fields[2]))
        else { return nil }
        return Request(id: id, command: command)
    }

    static func encode(_ response: Response) -> String {
        "v2|\(response.requestID.uuidString.lowercased())|\(response.acknowledgement.rawValue)"
            + "|\(response.family?.rawValue ?? "-")"
    }

    static func decodeResponse(_ payload: String?) -> Response? {
        guard let payload else { return nil }
        let fields = payload.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 4,
              fields[0] == "v2",
              let requestID = exactUUID(String(fields[1])),
              let acknowledgement = Acknowledgement(rawValue: String(fields[2]))
        else { return nil }
        let family: Family?
        if acknowledgement == .mounted {
            guard let mountedFamily = Family(rawValue: String(fields[3])) else { return nil }
            family = mountedFamily
        } else {
            guard fields[3] == "-" else { return nil }
            family = nil
        }
        return Response(
            requestID: requestID,
            acknowledgement: acknowledgement,
            family: family
        )
    }

    private static func exactUUID(_ rawValue: String) -> UUID? {
        guard let value = UUID(uuidString: rawValue),
              value.uuidString.lowercased() == rawValue.lowercased()
        else { return nil }
        return value
    }
}

struct PresentationTraceLaunchConfiguration: Equatable {
    let namespace: String
    let files: [URL]

    static func parse(arguments: [String]) throws -> PresentationTraceLaunchConfiguration? {
        var namespace: String?
        var files: [URL] = []
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case PresentationTraceWireProtocol.channelArgument:
                guard namespace == nil, arguments.indices.contains(index + 1),
                      let canonical = PresentationTraceWireProtocol.canonicalNamespace(
                          arguments[index + 1]
                      )
                else { throw PresentationTraceLaunchError.invalidChannel }
                namespace = canonical
                index += 2
            case PresentationTraceWireProtocol.fileArgument:
                guard arguments.indices.contains(index + 1) else {
                    throw PresentationTraceLaunchError.invalidFile
                }
                let path = arguments[index + 1]
                guard path.hasPrefix("/") else { throw PresentationTraceLaunchError.invalidFile }
                files.append(URL(fileURLWithPath: path).standardizedFileURL)
                index += 2
            default:
                index += 1
            }
        }

        guard let namespace else {
            guard files.isEmpty else { throw PresentationTraceLaunchError.missingChannel }
            return nil
        }
        guard !files.isEmpty else { throw PresentationTraceLaunchError.missingFiles }
        return PresentationTraceLaunchConfiguration(namespace: namespace, files: files)
    }
}

enum PresentationTraceLaunchError: LocalizedError {
    case invalidChannel
    case invalidFile
    case missingChannel
    case missingFiles

    var errorDescription: String? {
        switch self {
        case .invalidChannel:
            "The presentation trace channel must be one unique UUID."
        case .invalidFile:
            "Every presentation trace file must have an absolute path."
        case .missingChannel:
            "Presentation trace files require an explicit trace channel."
        case .missingFiles:
            "The presentation trace channel requires at least one trace file."
        }
    }
}
