import OSLog

enum PresentationInstrumentation {
    private static let logger = Logger(
        subsystem: OneViewApplicationIdentity.bundleIdentifier,
        category: "PointsOfInterest"
    )
    static let signposter = OSSignposter(logger: logger)

    static func measure<Value>(
        _ name: StaticString,
        operation: () throws -> Value
    ) rethrows -> Value {
        let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, interval) }
        return try operation()
    }

    static func measure<Value>(
        _ name: StaticString,
        isolation _: isolated (any Actor)? = #isolation,
        operation: () async throws -> Value
    ) async rethrows -> Value {
        let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, interval) }
        return try await operation()
    }
}
