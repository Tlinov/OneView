import Darwin
import Foundation

enum PresentationTraceNamedPipe {
    static let maximumPayloadBytes = 512

    struct Paths {
        let commands: String
        let acknowledgements: String
    }

    struct ServerEndpoints {
        let commands: Int32
        let acknowledgements: Int32
        let paths: Paths
    }

    struct ClientEndpoints {
        let commands: Int32
        let acknowledgements: Int32
    }

    static func paths(namespace: String) -> Paths? {
        PresentationTraceWireProtocol.canonicalNamespace(namespace).map {
            let root = "/tmp/oneview-presentation-trace-\($0)"
            return Paths(commands: root + ".commands", acknowledgements: root + ".acks")
        }
    }

    static func makeEndpoints(
        namespace: String
    ) throws -> ServerEndpoints {
        guard let paths = paths(namespace: namespace) else {
            throw PresentationTracePipeError.invalidNamespace
        }
        guard mkfifo(paths.commands, S_IRUSR | S_IWUSR) == 0 else {
            throw currentPOSIXError()
        }
        var madeAcknowledgements = false
        do {
            guard mkfifo(paths.acknowledgements, S_IRUSR | S_IWUSR) == 0 else {
                throw currentPOSIXError()
            }
            madeAcknowledgements = true
            let commands = Darwin.open(paths.commands, O_RDWR | O_NONBLOCK | O_NOFOLLOW)
            guard commands >= 0 else { throw currentPOSIXError() }
            let acknowledgements = Darwin.open(
                paths.acknowledgements,
                O_RDWR | O_NONBLOCK | O_NOFOLLOW
            )
            guard acknowledgements >= 0 else {
                Darwin.close(commands)
                throw currentPOSIXError()
            }
            do {
                try validateFileDescriptor(commands)
                try validateFileDescriptor(acknowledgements)
            } catch {
                Darwin.close(commands)
                Darwin.close(acknowledgements)
                throw error
            }
            return ServerEndpoints(
                commands: commands,
                acknowledgements: acknowledgements,
                paths: paths
            )
        } catch {
            unlink(paths.commands)
            if madeAcknowledgements { unlink(paths.acknowledgements) }
            throw error
        }
    }

    static func openClient(namespace: String) throws -> ClientEndpoints {
        guard let paths = paths(namespace: namespace) else {
            throw PresentationTracePipeError.invalidNamespace
        }
        try validateEndpoint(paths.commands)
        try validateEndpoint(paths.acknowledgements)
        let acknowledgements = Darwin.open(
            paths.acknowledgements,
            O_RDONLY | O_NONBLOCK | O_NOFOLLOW
        )
        guard acknowledgements >= 0 else { throw currentPOSIXError() }
        let commands = Darwin.open(paths.commands, O_WRONLY | O_NONBLOCK | O_NOFOLLOW)
        guard commands >= 0 else {
            Darwin.close(acknowledgements)
            throw currentPOSIXError()
        }
        do {
            try validateFileDescriptor(commands)
            try validateFileDescriptor(acknowledgements)
        } catch {
            Darwin.close(commands)
            Darwin.close(acknowledgements)
            throw error
        }
        return ClientEndpoints(commands: commands, acknowledgements: acknowledgements)
    }

    static func writeLine(_ payload: String, to fileDescriptor: Int32) throws {
        let bytes = Array((payload + "\n").utf8)
        guard bytes.count <= maximumPayloadBytes else {
            throw PresentationTracePipeError.payloadTooLarge
        }
        let written = bytes.withUnsafeBytes { buffer in
            Darwin.write(fileDescriptor, buffer.baseAddress, bytes.count)
        }
        guard written == bytes.count else { throw currentPOSIXError() }
    }

    static func readLine(from fileDescriptor: Int32) throws -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(128)
        while bytes.count < maximumPayloadBytes {
            var byte: UInt8 = 0
            let count = Darwin.read(fileDescriptor, &byte, 1)
            if count == 1 {
                if byte == 0x0A {
                    guard let value = String(bytes: bytes, encoding: .utf8) else {
                        throw PresentationTracePipeError.invalidPayload
                    }
                    return value
                }
                bytes.append(byte)
            } else if count == 0 {
                throw PresentationTracePipeError.closedEndpoint
            } else if errno == EINTR {
                continue
            } else {
                throw currentPOSIXError()
            }
        }
        throw PresentationTracePipeError.payloadTooLarge
    }

    static func waitUntilReadable(_ fileDescriptor: Int32, timeoutMilliseconds: Int32) throws -> Bool {
        var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
        while true {
            let result = Darwin.poll(&descriptor, 1, timeoutMilliseconds)
            if result > 0 { return descriptor.revents & Int16(POLLIN) != 0 }
            if result == 0 { return false }
            if errno == EINTR { continue }
            throw currentPOSIXError()
        }
    }

    private static func validateEndpoint(_ path: String) throws {
        var status = stat()
        guard lstat(path, &status) == 0 else { throw currentPOSIXError() }
        try validate(status)
    }

    private static func validateFileDescriptor(_ fileDescriptor: Int32) throws {
        var status = stat()
        guard fstat(fileDescriptor, &status) == 0 else { throw currentPOSIXError() }
        try validate(status)
    }

    private static func validate(_ status: stat) throws {
        let type = status.st_mode & S_IFMT
        let permissions = status.st_mode & 0o777
        guard type == S_IFIFO,
              status.st_uid == getuid(),
              permissions & (S_IRWXG | S_IRWXO) == 0
        else { throw PresentationTracePipeError.unsafeEndpoint }
    }

    private static func currentPOSIXError() -> Error {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

enum PresentationTracePipeError: Error {
    case invalidNamespace
    case payloadTooLarge
    case closedEndpoint
    case invalidPayload
    case unsafeEndpoint
}
