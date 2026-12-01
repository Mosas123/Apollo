import MediaPlayer
import SwiftUI
import UIKit

/// System volume slider (white thumb) for the player, like Apple Music.
struct PlayerVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = CenteredMPVolumeView()
        view.showsRouteButton = false
        view.tintColor = .white
        view.clipsToBounds = false
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

/// `MPVolumeView` top-aligns its internal `UISlider` inside its bounds by
/// default, leaving the track and thumb noticeably higher than adjacent icons.
/// Overriding `volumeSliderRect(forBounds:)` centers the slider cleanly during
/// `MPVolumeView`'s own layout pass without mutating subview frames or
/// re-triggering layout.
private final class CenteredMPVolumeView: MPVolumeView {
    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        let rect = super.volumeSliderRect(forBounds: bounds)
        let height = rect.height > 0 ? rect.height : bounds.height
        let centeredY = bounds.midY - height / 2
        let trackOffset: CGFloat
        if let slider = subviews.first(where: { $0 is UISlider }) as? UISlider {
            let track = slider.trackRect(forBounds: CGRect(x: 0, y: 0, width: bounds.width, height: height))
            trackOffset = track.height > 0 ? (height / 2 - track.midY) : 0
        } else {
            trackOffset = 0
        }
        return CGRect(
            x: bounds.minX,
            y: centeredY + trackOffset,
            width: bounds.width,
            height: height
        )
    }
}
