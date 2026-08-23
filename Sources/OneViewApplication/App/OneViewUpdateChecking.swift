import Foundation
import OneView

@MainActor
package protocol OneViewUpdateChecking: AnyObject {
    var canCheckForUpdates: Bool { get }
    func checkForUpdates()
}

@MainActor
final class UnavailableUpdateChecker: OneViewUpdateChecking {
    static let shared = UnavailableUpdateChecker()

    var canCheckForUpdates: Bool {
        false
    }

    func checkForUpdates() {}
}
