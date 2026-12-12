import SwiftUI

/// Wide enough for the artwork beside the controls. The system clamps it to
/// what fits, so a half-folded iPhone gets the stacked layout instead.
struct PlayerPresentationSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: 880, height: 600)
    }
}

extension PresentationSizing where Self == PlayerPresentationSizing {
    static var player: Self { PlayerPresentationSizing() }
}
