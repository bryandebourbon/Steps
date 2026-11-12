import CoreImage
import SwiftUI
import UIKit

struct CropJob: Identifiable {
    let id = UUID()
    var image: UIImage
    var title: String
    var friendCode: String?
    var email: String = ""
}

struct PhotoCropSheet: View {
    var image: UIImage
    var title: String
    var onCancel: () -> Void
    var onSave: (UIImage) -> Void

    @State private var source: UIImage
    @State private var shown: UIImage
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var dragOrigin: CGSize = .zero
    @State private var pinchOrigin: CGFloat = 1
    @State private var light: Double = 0
    @State private var side: CGFloat = 280

    init(image: UIImage, title: String, onCancel: @escaping () -> Void, onSave: @escaping (UIImage) -> Void) {
        self.image = image
        self.title = title
        self.onCancel = onCancel
        self.onSave = onSave
        let prepared = PhotoFraming.prepared(image)
        _source = State(initialValue: prepared)
        _shown = State(initialValue: prepared)
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button("Cancel", action: onCancel)
                    .font(.system(size: 17, weight: .regular))
                Spacer()
                Button("Use photo") {
                    onSave(PhotoFraming.cropped(image: shown, side: side, scale: scale, offset: offset))
                }
                .font(.system(size: 17, weight: .semibold))
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)

            Text(title)
                .font(.system(size: 20, weight: .semibold))
            Text("Drag to move. Pinch to zoom.")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))

            cropWindow
                .frame(maxWidth: .infinity)
                .frame(height: 340)

            VStack(alignment: .leading, spacing: 16) {
                sliderRow("Zoom", value: zoomBinding, range: 1...4)
                sliderRow("Light", value: lightBinding, range: -0.35...0.35)
                Button("Reset", action: reset)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 24)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .foregroundStyle(.white)
        .tint(.white)
        .interactiveDismissDisabled()
    }

    private var cropWindow: some View {
        GeometryReader { geo in
            let diameter = min(geo.size.width - 48, 320)
            let display = PhotoFraming.displaySize(image: shown.size, side: diameter, scale: scale)
            ZStack {
                framedImage(display)
                    .opacity(0.35)
                framedImage(display)
                    .frame(width: diameter, height: diameter)
                    .clipShape(Circle())
                Circle()
                    .stroke(Color.white, lineWidth: 1.5)
                    .frame(width: diameter, height: diameter)
            }
            .frame(width: diameter, height: diameter)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(drag)
            .simultaneousGesture(pinch)
            .onAppear { side = diameter }
            .onChange(of: diameter) { _, newSide in
                side = newSide
                offset = PhotoFraming.clamped(offset, image: shown.size, side: newSide, scale: scale)
                dragOrigin = offset
            }
        }
    }

    private func framedImage(_ display: CGSize) -> some View {
        Image(uiImage: shown)
            .resizable()
            .frame(width: display.width, height: display.height)
            .offset(offset)
    }

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                let proposed = CGSize(
                    width: dragOrigin.width + value.translation.width,
                    height: dragOrigin.height + value.translation.height
                )
                offset = PhotoFraming.clamped(proposed, image: shown.size, side: side, scale: scale)
            }
            .onEnded { _ in
                dragOrigin = offset
            }
    }

    private var pinch: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let next = min(max(pinchOrigin * value, 1), 4)
                scale = next
                offset = PhotoFraming.clamped(offset, image: shown.size, side: side, scale: next)
            }
            .onEnded { _ in
                pinchOrigin = scale
                dragOrigin = offset
            }
    }

    private var zoomBinding: Binding<Double> {
        Binding(
            get: { Double(scale) },
            set: { newValue in
                scale = CGFloat(newValue)
                pinchOrigin = scale
                offset = PhotoFraming.clamped(offset, image: shown.size, side: side, scale: scale)
                dragOrigin = offset
            }
        )
    }

    private var lightBinding: Binding<Double> {
        Binding(
            get: { light },
            set: { newValue in
                light = newValue
                shown = PhotoFraming.brightened(source, amount: CGFloat(newValue))
            }
        )
    }

    private func sliderRow(_ name: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.55))
            Slider(value: value, in: range)
        }
    }

    private func reset() {
        scale = 1
        pinchOrigin = 1
        offset = .zero
        dragOrigin = .zero
        light = 0
        shown = source
    }
}

enum PhotoFraming {
    static func prepared(_ image: UIImage) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        let cap: CGFloat = 1600
        let fitted = longest > cap ? cap / longest : 1
        let size = CGSize(width: max(image.size.width * fitted, 1), height: max(image.size.height * fitted, 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func brightened(_ image: UIImage, amount: CGFloat) -> UIImage {
        guard abs(amount) > 0.001,
              let ciImage = CIImage(image: image),
              let filter = CIFilter(name: "CIColorControls") else { return image }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(amount, forKey: kCIInputBrightnessKey)
        guard let output = filter.outputImage else { return image }
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(output, from: output.extent) else { return image }
        return UIImage(cgImage: cgImage)
    }

    static func displaySize(image: CGSize, side: CGFloat, scale: CGFloat) -> CGSize {
        let base = baseSize(image: image, side: side)
        return CGSize(width: base.width * scale, height: base.height * scale)
    }

    static func clamped(_ proposed: CGSize, image: CGSize, side: CGFloat, scale: CGFloat) -> CGSize {
        let display = displaySize(image: image, side: side, scale: scale)
        let maxX = max(0, (display.width - side) / 2)
        let maxY = max(0, (display.height - side) / 2)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    static func cropped(image: UIImage, side: CGFloat, scale: CGFloat, offset: CGSize) -> UIImage {
        let output: CGFloat = 512
        let display = displaySize(image: image.size, side: max(side, 1), scale: scale)
        let factor = output / max(side, 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: output, height: output), format: format)
        return renderer.image { _ in
            UIColor.black.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: output, height: output))
            let drawSize = CGSize(width: display.width * factor, height: display.height * factor)
            let origin = CGPoint(
                x: output / 2 + offset.width * factor - drawSize.width / 2,
                y: output / 2 + offset.height * factor - drawSize.height / 2
            )
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
    }

    private static func baseSize(image: CGSize, side: CGFloat) -> CGSize {
        guard image.width > 0, image.height > 0 else { return CGSize(width: side, height: side) }
        let aspect = image.width / image.height
        if aspect >= 1 {
            return CGSize(width: side * aspect, height: side)
        }
        return CGSize(width: side, height: side / aspect)
    }
}
