import Foundation
import OneView

package func presentationResolverFixture(
    _ plan: PresentationPlan
) -> PresentationResolver {
    PresentationResolver { _ in plan }
}
