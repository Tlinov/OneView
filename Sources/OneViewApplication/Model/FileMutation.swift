import Foundation
import OneView

/// The filesystem result together with the exact visible file that initiated it.
/// The target survives suspension and keeps the result bound to its initiating file.
struct FileMutationTarget {
    let asset: ImageAsset
    let browsingSessionID: UUID

    var sourceURL: URL {
        asset.url.standardizedFileURL
    }
}

enum FileMutation {
    case moved(FileMutationTarget, destinationURL: URL)
    case removed(FileMutationTarget)

    var target: FileMutationTarget {
        switch self {
        case let .moved(target, _), let .removed(target):
            target
        }
    }
}
