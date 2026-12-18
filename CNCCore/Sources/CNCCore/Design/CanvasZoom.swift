import Foundation

/// How far the studio's canvas is zoomed in on the sheet, and where it has been moved to.
///
/// The canvas first fits the sheet in its view. A zoom then maps each point of that
/// fitted picture to `point × scale + offset`, in view points. Fitted is the widest
/// view there is: the canvas never shows the sheet smaller than that.
public struct CanvasZoom: Equatable, Sendable {
    /// The view and the sheet as fitted in it, in view points.
    public struct Frame: Equatable, Sendable {
        public var viewWidth: Double
        public var viewHeight: Double
        public var sheetX: Double
        public var sheetY: Double
        public var sheetWidth: Double
        public var sheetHeight: Double
        /// How close to the middle of the view an edge of a zoomed sheet may be brought.
        public var marginPoints: Double

        public init(
            viewWidth: Double, viewHeight: Double,
            sheetX: Double, sheetY: Double, sheetWidth: Double, sheetHeight: Double,
            marginPoints: Double
        ) {
            self.viewWidth = viewWidth
            self.viewHeight = viewHeight
            self.sheetX = sheetX
            self.sheetY = sheetY
            self.sheetWidth = sheetWidth
            self.sheetHeight = sheetHeight
            self.marginPoints = marginPoints
        }
    }

    public private(set) var scale: Double
    public private(set) var offsetX: Double
    public private(set) var offsetY: Double

    /// The whole sheet in view.
    public static let fit = CanvasZoom(scale: 1, offsetX: 0, offsetY: 0)
    /// The closest the canvas zooms in.
    public static let most = 8.0
    /// One press of a zoom button.
    public static let step = 1.5

    private init(scale: Double, offsetX: Double, offsetY: Double) {
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    public var isFit: Bool { scale <= 1 }
    public var canZoomIn: Bool { scale < Self.most - 1e-6 }
    public var canZoomOut: Bool { !isFit }
    public var percent: Int { Int((scale * 100).rounded()) }

    /// Where a point of the fitted picture is shown.
    public func place(x: Double, y: Double) -> (x: Double, y: Double) {
        (x * scale + offsetX, y * scale + offsetY)
    }

    /// Zooms by `factor`, keeping what is shown at the given view point where it is.
    public func zoomed(by factor: Double, aboutX: Double, aboutY: Double, in frame: Frame) -> CanvasZoom {
        guard factor.isFinite, factor > 0, aboutX.isFinite, aboutY.isFinite else { return self }
        let next = min(max(scale * factor, 1), Self.most)
        guard next > 1 + 1e-6 else { return .fit }
        let ratio = next / scale
        return CanvasZoom(
            scale: next,
            offsetX: aboutX - (aboutX - offsetX) * ratio,
            offsetY: aboutY - (aboutY - offsetY) * ratio
        ).settled(in: frame)
    }

    /// Moves a zoomed sheet with the fingers. A fitted sheet stays where it is.
    public func panned(dx: Double, dy: Double, in frame: Frame) -> CanvasZoom {
        guard !isFit, dx.isFinite, dy.isFinite else { return self }
        return CanvasZoom(scale: scale, offsetX: offsetX + dx, offsetY: offsetY + dy).settled(in: frame)
    }

    /// One step closer or further, about the middle of the view.
    public func stepped(closer: Bool, in frame: Frame) -> CanvasZoom {
        zoomed(
            by: closer ? Self.step : 1 / Self.step,
            aboutX: frame.viewWidth / 2,
            aboutY: frame.viewHeight / 2,
            in: frame
        )
    }

    /// The same zoom, kept within what the view allows: the sheet is never moved out
    /// of sight, and a side of it that still fits in the view stays centred.
    public func settled(in frame: Frame) -> CanvasZoom {
        guard !isFit else { return .fit }
        return CanvasZoom(
            scale: scale,
            offsetX: Self.settle(
                offsetX, scale: scale, start: frame.sheetX, length: frame.sheetWidth,
                view: frame.viewWidth, margin: frame.marginPoints
            ),
            offsetY: Self.settle(
                offsetY, scale: scale, start: frame.sheetY, length: frame.sheetHeight,
                view: frame.viewHeight, margin: frame.marginPoints
            )
        )
    }

    private static func settle(
        _ offset: Double, scale: Double, start: Double, length: Double, view: Double, margin: Double
    ) -> Double {
        let size = length * scale
        let origin = start * scale
        guard size > view - 2 * margin else {
            return (view - size) / 2 - origin
        }
        let most = margin - origin
        let least = view - margin - size - origin
        return min(max(offset, least), most)
    }
}
