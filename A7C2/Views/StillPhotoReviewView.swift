import SwiftUI
import ImageIO

struct StillPhotoReviewView: View {
    let url: URL
    var title = "照片预览"
    var isRAW = false
    var exportURL: (() throws -> URL)? = nil
    @State private var exportError: String?
    @State private var image: UIImage?
    @State private var failed = false
    @State private var sharing: ShareItem?
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SheetHeader(title: title)
                Button { share() } label: { Image(systemName: "square.and.arrow.up").font(.system(size: 15)).frame(width: 44, height: 44) }
                    .padding(.trailing, 12).accessibilityLabel("导出当前照片原文件")
            }
            if let image { ZoomablePhoto(image: image) }
            else if failed {
                VStack(spacing: 12) {
                    Image(systemName: isRAW ? "doc.richtext" : "photo").font(.largeTitle)
                    Text(isRAW ? "此设备暂不支持预览这个 RAW 文件。" : "此设备无法显示这个图像文件。")
                    Text("原文件保留，可导出到支持该格式的 App。").font(.subheadline).foregroundColor(Studio.muted)
                    Button("导出原文件") { share() }.buttonStyle(StudioCompactButtonStyle()).frame(minHeight: 44)
                }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            else { Spacer(); ProgressView(); Spacer() }
        }.background(Color.black).tint(Studio.accent)
            .task(id: url) {
                image = nil
                failed = false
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
            .alert("导出文件", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("知道了", role: .cancel) { exportError = nil }
            } message: { Text(exportError ?? "") }
    }

    private func share() {
        do { sharing = ShareItem(url: try exportURL?() ?? url) }
        catch { exportError = error.localizedDescription }
    }
}

struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage
    var fillFrame = false
    var showTransparency = false
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIScrollView {
        let view = PhotoScrollView()
        view.minimumZoomScale = 1; view.maximumZoomScale = 4
        view.delegate = context.coordinator; view.backgroundColor = showTransparency ? .clear : .black; view.isOpaque = !showTransparency
        view.showsHorizontalScrollIndicator = false; view.showsVerticalScrollIndicator = false
        view.imageView.contentMode = fillFrame ? .scaleAspectFill : .scaleAspectFit; view.imageView.clipsToBounds = true; view.imageView.image = image
        view.addSubview(view.imageView)
        context.coordinator.imageView = view.imageView
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2; view.addGestureRecognizer(doubleTap)
        return view
    }
    func updateUIView(_ view: UIScrollView, context: Context) {
        guard let view = view as? PhotoScrollView else { return }
        view.backgroundColor = showTransparency ? .clear : .black; view.isOpaque = !showTransparency
        view.imageView.contentMode = fillFrame ? .scaleAspectFill : .scaleAspectFit
        if view.imageView.image !== image { view.imageView.image = image }
    }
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
