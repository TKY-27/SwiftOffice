import SwiftPPTX
import SwiftUI

/// Pass a rendered slide or thumbnail from a background task.
/// Use the slide's text as the accessibility label.
struct SlidePreview: View {
    let image: CGImage
    let label: String

    var body: some View {
        Image(image, scale: 1, label: Text(label))
            .resizable()
            .scaledToFit()
    }
}
