import Foundation
@testable import Imagen

func presentationResolverFixture(
    _ plan: PresentationPlan
) -> PresentationResolver {
    PresentationResolver { _ in plan }
}
