import Foundation
@testable import OneView

func presentationResolverFixture(
    _ plan: PresentationPlan
) -> PresentationResolver {
    PresentationResolver { _ in plan }
}
