import Foundation

/// The single retry boundary for complete source-backed documents. Each
/// attempt owns its own stat, admission and transient reservation, so a file
/// that grows or shrinks never runs under the previous size's budget.
enum StableSourcePreparation {
    struct Request {
        let url: URL
        let family: PresentationSourceFamily
        let admissionPolicy: PresentationSourceAdmissionPolicy
        let memoryBudget: PresentationMemoryBudget
        let priority: TaskPriority
        let workPriority: PresentationMemoryBudget.WorkPriority?
    }

    typealias SourceReader = @Sendable (
        _ url: URL,
        _ expectedBytes: Int,
        _ maximumBytes: Int
    ) async throws -> StableFileContentRead

    static func prepare<Value: Sendable>(
        _ request: Request,
        readSource: @escaping SourceReader = Self.readSource,
        transform: @escaping @Sendable (StableFileContentSnapshot) throws -> Value
    ) async throws -> Value {
        let resolvedPriority = request.workPriority
            ?? PresentationMemoryBudget.WorkPriority(taskPriority: request.priority)
        for _ in 0 ..< 2 {
            try Task.checkCancellation()
            let admission = try request.admissionPolicy.admit(
                request.url,
                family: request.family
            )
            let result: AttemptResult<Value> = try await request.memoryBudget.withReservation(
                cost: admission.estimatedWorkingBytes,
                priority: resolvedPriority
            ) {
                let worker = Task.detached(priority: request.priority) { () throws -> AttemptResult<Value> in
                    try Task.checkCancellation()
                    switch try await readSource(
                        request.url,
                        admission.fileBytes,
                        request.admissionPolicy.maximumBytes(for: request.family)
                    ) {
                    case let .snapshot(snapshot):
                        return try .value(transform(snapshot))
                    case .changed:
                        return .changed
                    }
                }
                return try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
            }
            switch result {
            case let .value(value):
                return value
            case .changed:
                continue
            }
        }
        throw PresentationPreparationError.sourceChangedDuringPreparation
    }

    static func readSource(
        _ url: URL,
        expectedBytes: Int,
        maximumBytes: Int
    ) async throws -> StableFileContentRead {
        try StableFileContentReader.readAttempt(
            url,
            expectedBytes: expectedBytes,
            maximumBytes: maximumBytes
        )
    }

    private enum AttemptResult<Value: Sendable> {
        case value(Value)
        case changed
    }
}
