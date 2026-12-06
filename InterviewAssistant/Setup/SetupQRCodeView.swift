import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

struct SetupQRCodeView: View {
    let text: String
    private let context = CIContext()
    private let filter = CIFilter.qrCodeGenerator()
    var body: some View {
        if let image = makeImage() { Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit() }
        else { Image(systemName: "qrcode").resizable().scaledToFit() }
    }
    private func makeImage() -> CGImage? {
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return context.createCGImage(output, from: output.extent)
    }
}
