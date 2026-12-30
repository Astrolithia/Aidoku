import SwiftUI
import UIKit

struct MobileZoomablePageView: UIViewRepresentable {
    let pageID: String
    let image: UIImage
    var horizontalMargin: CGFloat = 0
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

        let containerView = UIView()
        containerView.backgroundColor = .clear
        containerView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(containerView)

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(imageView)

        let leadingConstraint = imageView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: horizontalMargin)
        let trailingConstraint = imageView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -horizontalMargin)

        NSLayoutConstraint.activate([
            containerView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            containerView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            containerView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            containerView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            containerView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            leadingConstraint,
            trailingConstraint,
            imageView.topAnchor.constraint(equalTo: containerView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        context.coordinator.scrollView = scrollView
        context.coordinator.containerView = containerView
        context.coordinator.imageView = imageView
        context.coordinator.leadingConstraint = leadingConstraint
        context.coordinator.trailingConstraint = trailingConstraint
        context.coordinator.currentPageID = pageID
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onZoomChange = onZoomChange
        context.coordinator.imageView?.image = image
        if context.coordinator.leadingConstraint?.constant != horizontalMargin {
            context.coordinator.leadingConstraint?.constant = horizontalMargin
            context.coordinator.trailingConstraint?.constant = -horizontalMargin
            if scrollView.zoomScale != 1 {
                scrollView.setZoomScale(1, animated: false)
                onZoomChange?(false)
            }
        }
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
        weak var containerView: UIView?
        weak var imageView: UIImageView?
        var leadingConstraint: NSLayoutConstraint?
        var trailingConstraint: NSLayoutConstraint?
        var currentPageID = ""

        init(onTap: @escaping (CGPoint) -> Void, onZoomChange: ((Bool) -> Void)?) {
            self.onTap = onTap
            self.onZoomChange = onZoomChange
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView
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
            guard let scrollView, let targetView = containerView ?? imageView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: targetView)
                let scale: CGFloat = 2.5
                let width = scrollView.bounds.width / scale
                let height = scrollView.bounds.height / scale
                let rect = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}
