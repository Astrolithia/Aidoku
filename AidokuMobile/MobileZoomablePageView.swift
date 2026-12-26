import SwiftUI
import UIKit

struct MobileZoomablePageView: UIViewRepresentable {
    let pageID: String
    let image: UIImage
    let onTap: (CGPoint) -> Void
    var onZoomChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap, onZoomChange: onZoomChange)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        context.coordinator.scrollView = scrollView
        context.coordinator.imageView = imageView
        context.coordinator.currentPageID = pageID
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onZoomChange = onZoomChange
        context.coordinator.imageView?.image = image
        if context.coordinator.currentPageID != pageID {
            context.coordinator.currentPageID = pageID
            if scrollView.zoomScale != 1 {
                scrollView.setZoomScale(1, animated: false)
                onZoomChange?(false)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var onTap: (CGPoint) -> Void
        var onZoomChange: ((Bool) -> Void)?
        weak var scrollView: UIScrollView?
        weak var imageView: UIImageView?
        var currentPageID = ""

        init(onTap: @escaping (CGPoint) -> Void, onZoomChange: ((Bool) -> Void)?) {
            self.onTap = onTap
            self.onZoomChange = onZoomChange
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            onZoomChange?(scrollView.zoomScale > 1.02)
        }

        @objc func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view, view.bounds.width > 0 else { return }
            let point = recognizer.location(in: view)
            onTap(CGPoint(x: min(max(point.x / view.bounds.width, 0), 1),
                          y: min(max(point.y / max(1, view.bounds.height), 0), 1)))
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: imageView)
                let scale: CGFloat = 2.5
                let width = scrollView.bounds.width / scale
                let height = scrollView.bounds.height / scale
                let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}
