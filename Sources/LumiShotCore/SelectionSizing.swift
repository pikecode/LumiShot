import CoreGraphics

public enum SelectionSizing: Equatable, Sendable {
    case free
    case pixels(Int, Int)
    case ratio(Int, Int)

    /// 尺寸以原图像素为准，尽量保持原选区的中心位置。
    public func fit(_ selection: CGRect, in bounds: CGRect, scale: CGFloat) -> CGRect? {
        guard scale.isFinite, scale > 0, !bounds.isEmpty else { return nil }
        let size: CGSize
        switch self {
        case .free:
            return selection
        case .pixels(let width, let height):
            guard width > 0, height > 0 else { return nil }
            size = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        case .ratio:
            guard let fitted = ratioSize(target: selection.size, limit: bounds.size, scale: scale) else { return nil }
            size = fitted
        }
        guard size.width <= bounds.width, size.height <= bounds.height else { return nil }
        let x = ((selection.midX - size.width / 2) * scale).rounded() / scale
        let y = ((selection.midY - size.height / 2) * scale).rounded() / scale
        return CGRect(x: min(max(bounds.minX, x), bounds.maxX - size.width),
                      y: min(max(bounds.minY, y), bounds.maxY - size.height),
                      width: size.width, height: size.height)
    }

    public func resize(from anchor: CGPoint, to point: CGPoint, in bounds: CGRect, scale: CGFloat) -> CGRect? {
        let right = point.x >= anchor.x
        let up = point.y >= anchor.y
        let limit = CGSize(width: right ? bounds.maxX - anchor.x : anchor.x - bounds.minX,
                           height: up ? bounds.maxY - anchor.y : anchor.y - bounds.minY)
        let target = CGSize(width: abs(point.x - anchor.x), height: abs(point.y - anchor.y))
        guard let size = ratioSize(target: target, limit: limit, scale: scale) else { return nil }
        return CGRect(x: right ? anchor.x : anchor.x - size.width,
                      y: up ? anchor.y : anchor.y - size.height,
                      width: size.width, height: size.height)
    }

    private func ratioSize(target: CGSize, limit: CGSize, scale: CGFloat) -> CGSize? {
        guard case .ratio(let w, let h) = self, w > 0, h > 0, scale.isFinite, scale > 0 else { return nil }
        let width = CGFloat(w), height = CGFloat(h)
        // 取比例的整数倍，避免裁剪时宽高分别取整造成偏差。
        let maximum = (min(limit.width / width, limit.height / height) * scale).rounded(.down)
        guard maximum >= 1 else { return nil }
        let requested = (max(target.width / width, target.height / height) * scale).rounded()
        let units = min(maximum, max(1, requested))
        return CGSize(width: width * units / scale, height: height * units / scale)
    }
}
