import OSLog

package enum PresentationInstrumentation {
    private static let logger = Logger(
        subsystem: OneViewApplicationIdentity.bundleIdentifier,
        category: "PointsOfInterest"
    )
    package static let signposter = OSSignposter(logger: logger)

    package static func measure<Value>(
        _ name: StaticString,
        operation: () throws -> Value
    ) rethrows -> Value {
        let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, interval) }
        return try operation()
    }

    package static func measure<Value>(
        _ name: StaticString,
        isolation _: isolated (any Actor)? = #isolation,
        operation: () async throws -> Value
    ) async rethrows -> Value {
        let interval = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, interval) }
        return try await operation()
    }
}
