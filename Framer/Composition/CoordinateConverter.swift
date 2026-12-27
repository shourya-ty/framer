import Foundation

struct CoordinateConverter {
    let visible: CGRect // normalized bounds of the preview in Vision space
    let mirrored: Bool

    init?(upright: CGSize, viewport: CGSize, mirrored: Bool = false) {
        guard [upright.width, upright.height, viewport.width, viewport.height].allSatisfy({
            $0.isFinite && $0 > 0
        }) else { return nil }
        let scale = max(viewport.width / upright.width, viewport.height / upright.height)
        let width = min(1, viewport.width / (scale * upright.width))
        let height = min(1, viewport.height / (scale * upright.height))
        visible = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
        self.mirrored = mirrored
    }

    func map(_ box: CGRect) -> CGRect? {
        guard !box.isEmpty, !box.isInfinite else { return nil }
        let clipped = box.intersection(visible)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return CGRect(
            x: (mirrored ? visible.maxX - clipped.maxX : clipped.minX - visible.minX) / visible.width,
            y: (visible.maxY - clipped.maxY) / visible.height,
            width: clipped.width / visible.width,
            height: clipped.height / visible.height
        )
    }
}
