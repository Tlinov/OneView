import CoreGraphics
import Foundation

struct PDFPreparationPlan: Equatable {
    let fileBytes: Int
    let estimatedWorkingBytes: Int
}

/// One admission rule for both passive PDF metadata and a visible PDFKit
/// document. The document itself belongs to its lifecycle slot after commit;
/// this policy bounds only the temporary parse working set.
struct PDFPreparationMemoryPolicy {
    static let standard: PDFPreparationMemoryPolicy = {
        let transient = PresentationMemoryBudget.Limits.current.maximumTransientBytes
        return PDFPreparationMemoryPolicy(
            maximumSourceBytes: transient / 2,
            minimumWorkingBytes: 8 * 1024 * 1024,
            workingSetMultiplier: 2
        )
    }()

    let maximumSourceBytes: Int
    let minimumWorkingBytes: Int
    let workingSetMultiplier: Int

    init(
        maximumSourceBytes: Int,
        minimumWorkingBytes: Int = 8 * 1024 * 1024,
        workingSetMultiplier: Int = 2
    ) {
        self.maximumSourceBytes = max(maximumSourceBytes, 1)
        self.minimumWorkingBytes = max(minimumWorkingBytes, 1)
        self.workingSetMultiplier = max(workingSetMultiplier, 1)
    }

    func plan(_ url: URL) throws -> PDFPreparationPlan {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        } catch {
            throw PresentationPreparationError.unreadable
        }
        guard values.isRegularFile != false, let fileBytes = values.fileSize else {
            throw PresentationPreparationError.unreadable
        }
        return try plan(fileBytes: fileBytes)
    }

    func plan(fileBytes: Int) throws -> PDFPreparationPlan {
        guard fileBytes >= 0, fileBytes <= maximumSourceBytes else {
            throw PresentationPreparationError.resourceLimitExceeded(
                actualBytes: max(fileBytes, 0),
                maximumBytes: maximumSourceBytes
            )
        }
        let (multiplied, overflow) = fileBytes.multipliedReportingOverflow(
            by: workingSetMultiplier
        )
        guard !overflow else {
            throw PresentationPreparationError.resourceLimitExceeded(
                actualBytes: fileBytes,
                maximumBytes: maximumSourceBytes
            )
        }
        return PDFPreparationPlan(
            fileBytes: fileBytes,
            estimatedWorkingBytes: max(multiplied, minimumWorkingBytes)
        )
    }
}

struct PDFWarmMetadata {
    let pageCount: Int
    let firstPageGeometry: ImageSourceGeometry
    let sourceFingerprint: String
    let contentColumn: PDFContentColumn?

    var byteCost: Int {
        MemoryLayout<Self>.stride + sourceFingerprint.utf8.count
    }

    static func load(
        _ url: URL,
        password: String? = nil,
        priority: TaskPriority = Task.currentPriority,
        memoryBudget: PresentationMemoryBudget = .shared,
        memoryPolicy: PDFPreparationMemoryPolicy = .standard,
        columnSamplePage: Int? = nil
    ) async throws -> PDFWarmMetadata {
        let plan = try memoryPolicy.plan(url)
        return try await memoryBudget.withReservation(
            cost: plan.estimatedWorkingBytes,
            priority: .init(taskPriority: priority)
        ) {
            try await Task.detached(priority: priority) {
                try loadSynchronously(url, password: password, columnSamplePage: columnSamplePage)
            }.value
        }
    }

    private static func loadSynchronously(
        _ url: URL, password: String?, columnSamplePage: Int?
    ) throws -> PDFWarmMetadata {
        try Task.checkCancellation()
        let normalizedURL = url.standardizedFileURL
        let fingerprint = FileContentFingerprint.make(for: normalizedURL)
        guard let document = CGPDFDocument(normalizedURL as CFURL) else {
            throw PresentationPreparationError.unreadable
        }
        if let password, document.isEncrypted {
            _ = password.withCString { document.unlockWithPassword($0) }
        }
        guard !document.isEncrypted || document.isUnlocked else {
            throw PresentationPreparationError.passwordProtected
        }
        guard document.numberOfPages > 0, let page = document.page(at: 1) else {
            throw PresentationPreparationError.unreadable
        }
        let bounds = page.getBoxRect(.cropBox).size
        let rotation = ((page.rotationAngle % 360) + 360) % 360
        let displayedSize = rotation == 90 || rotation == 270
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds
        let column = columnSamplePage.map {
            PDFContentColumnDetector.detect(in: document, preferredPageIndex: $0)
        }
        try Task.checkCancellation()
        guard fingerprint == FileContentFingerprint.make(for: normalizedURL) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        return PDFWarmMetadata(
            pageCount: document.numberOfPages,
            firstPageGeometry: .points(displayedSize),
            sourceFingerprint: fingerprint,
            contentColumn: column
        )
    }
}

/// Immutable identity and parse admission for one visible PDF.
///
/// PDFKit objects deliberately do not cross this source boundary. The native
/// `PDFDocument` is created later by `PDFPresentationController` on the main
/// actor, where its `PDFView` also lives and where both are retired together.
struct PDFPreparedSource {
    let url: URL
    let sourceFingerprint: String
    let pageCount: Int
    let firstPageGeometry: ImageSourceGeometry

    let parseWorkingBytes: Int
    let memoryBudget: PresentationMemoryBudget
    let memoryPolicy: PDFPreparationMemoryPolicy
    let contentColumn: PDFContentColumn?

    static func load(
        _ url: URL,
        password: String? = nil,
        priority: TaskPriority = Task.currentPriority,
        memoryBudget: PresentationMemoryBudget = .shared,
        memoryPolicy: PDFPreparationMemoryPolicy = .standard,
        columnSamplePage: Int? = nil
    ) async throws -> PDFPreparedSource {
        let normalizedURL = url.standardizedFileURL
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSource",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSource", interval) }

        let metadata = try await PDFWarmMetadata.load(
            normalizedURL,
            password: password,
            priority: priority,
            memoryBudget: memoryBudget,
            memoryPolicy: memoryPolicy,
            columnSamplePage: columnSamplePage
        )
        return try PDFPreparedSource(
            url: normalizedURL,
            metadata: metadata,
            memoryBudget: memoryBudget,
            memoryPolicy: memoryPolicy
        )
    }

    init(
        url: URL,
        metadata: PDFWarmMetadata,
        memoryBudget: PresentationMemoryBudget,
        memoryPolicy: PDFPreparationMemoryPolicy = .standard
    ) throws {
        let normalizedURL = url.standardizedFileURL
        let plan = try memoryPolicy.plan(normalizedURL)
        self.url = normalizedURL
        sourceFingerprint = metadata.sourceFingerprint
        pageCount = metadata.pageCount
        firstPageGeometry = metadata.firstPageGeometry
        parseWorkingBytes = plan.estimatedWorkingBytes
        self.memoryBudget = memoryBudget
        self.memoryPolicy = memoryPolicy
        contentColumn = metadata.contentColumn
    }
}
