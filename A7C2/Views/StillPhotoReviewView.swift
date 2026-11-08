import SwiftUI
import ImageIO

struct StillPhotoReviewView: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failed = false
    @State private var sharing: ShareItem?
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SheetHeader(title: "照片预览")
                Button { sharing = ShareItem(url: url) } label: { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }.padding(.trailing, 16)
            }
            if let image { ZoomablePhoto(image: image) }
            else if failed { Spacer(); Text("无法读取这张照片"); Spacer() }
            else { Spacer(); ProgressView(); Spacer() }
        }.background(Color.black).tint(Studio.accent)
            .task(id: url) {
                let file = url
                let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                  kCGImageSourceCreateThumbnailWithTransform: true,
                                                  kCGImageSourceThumbnailMaxPixelSize: 4096]
                    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                          let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                    return UIImage(cgImage: cg)
                }.value
                guard !Task.isCancelled else { return }
                image = decoded; failed = decoded == nil
            }
            .sheet(item: $sharing) { ShareSheet(items: [$0.url]) }
    }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIScrollView {
        let view = PhotoScrollView()
        view.minimumZoomScale = 1; view.maximumZoomScale = 4
        view.delegate = context.coordinator; view.backgroundColor = .black
        view.showsHorizontalScrollIndicator = false; view.showsVerticalScrollIndicator = false
        view.imageView.contentMode = .scaleAspectFit; view.imageView.image = image
        view.addSubview(view.imageView)
        context.coordinator.imageView = view.imageView
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2; view.addGestureRecognizer(doubleTap)
        return view
    }
    func updateUIView(_ view: UIScrollView, context: Context) { }
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? UIScrollView else { return }
            view.setZoomScale(view.zoomScale > 1 ? 1 : 2, animated: true)
        }
    }
    final class PhotoScrollView: UIScrollView {
        let imageView = UIImageView()
        private var previousSize = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            if previousSize != bounds.size {
                previousSize = bounds.size; setZoomScale(1, animated: false)
                imageView.frame = CGRect(origin: .zero, size: bounds.size)
                contentSize = bounds.size
            }
        }
    }
}
