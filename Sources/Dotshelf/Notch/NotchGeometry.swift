import AppKit

/// Where the tray at the top of a screen sits: in a MacBook's notch, or as a small tab of its own on a screen
/// that has none.
struct NotchPlace: Equatable {
    /// The top edge's middle, in screen coordinates.
    var top: CGPoint
    /// How wide the notch (or the tab) is.
    var width: CGFloat
    /// Room the hardware notch takes at the top, where nothing can be shown. Nothing on a screen without one.
    var clear: CGFloat
    var isReal: Bool
    var screen: CGRect

    /// How far the lip hangs below the notch: enough for a row of words in dots.
    static let lip: CGFloat = 24
    /// The small curves where the shape meets the top edge.
    static let ear: CGFloat = 7
    /// Room round the shape for its glow and shadow while it is open or lit.
    static let margin: CGFloat = 22
    static let tabWidth: CGFloat = 188

    enum State { case rest, lip, open }

    /// The size of the black shape in a state. `holding` says whether the tray has anything in it.
    func size(_ state: State, holding: Bool) -> CGSize {
        switch state {
        case .rest:
            // A real notch with nothing in the tray shows nothing of ours; a tab is always there.
            let depth = isReal ? (holding ? clear + Self.lip : clear) : Self.lip
            return CGSize(width: width, height: depth)
        case .lip:
            return CGSize(width: width, height: clear + Self.lip)
        case .open:
            return ShelfView.traySize(notch: clear)
        }
    }

    /// The window's frame for a state, in screen coordinates. At rest it is exactly the shape, so nothing
    /// beside the notch is ever covered; lit or open it has room for the ears, the glow and the shadow.
    func frame(_ state: State, holding: Bool) -> CGRect {
        let size = size(state, holding: holding)
        let margin = state == .rest ? 0 : Self.margin
        return CGRect(x: top.x - size.width / 2 - margin, y: top.y - size.height - margin, width: size.width + margin * 2, height: size.height + margin)
    }

    /// Coming this near with something dragged opens the tray.
    var reach: CGRect {
        CGRect(x: top.x - width / 2 - 36, y: top.y - clear - Self.lip - 14, width: width + 72, height: clear + Self.lip + 14)
    }
}

enum NotchGeometry {
    /// Works out the place from a screen's measurements. Nil when the screen has no notch and tabs on such
    /// screens are not wanted.
    static func place(frame: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?, everywhere: Bool) -> NotchPlace? {
        if safeTop > 0, let left, let right, right.minX - left.maxX > 40 {
            let width = right.minX - left.maxX
            return NotchPlace(top: CGPoint(x: left.maxX + width / 2, y: frame.maxY), width: width, clear: safeTop, isReal: true, screen: frame)
        }
        guard everywhere else { return nil }
        return NotchPlace(top: CGPoint(x: frame.midX, y: frame.maxY), width: NotchPlace.tabWidth, clear: 0, isReal: false, screen: frame)
    }

    static func place(for screen: NSScreen, everywhere: Bool) -> NotchPlace? {
        // Debug: DOTSHELF_NOTCH=fake pretends every screen has a notch 190 wide and 32 deep.
        if App.environment["DOTSHELF_NOTCH"] == "fake" {
            return NotchPlace(top: CGPoint(x: screen.frame.midX, y: screen.frame.maxY), width: 190, clear: 32, isReal: true, screen: screen.frame)
        }
        return place(frame: screen.frame, safeTop: screen.safeAreaInsets.top, left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea, everywhere: everywhere)
    }

    /// The outline of the shape: flat against the top edge, small curves out to it at the top corners, round
    /// corners below. Always the same points in the same order, so one outline can turn into another.
    static func outline(width: CGFloat, height: CGFloat, centre: CGFloat, ear: CGFloat = NotchPlace.ear) -> CGPath {
        let path = CGMutablePath()
        let left = centre - width / 2, right = centre + width / 2
        let radius = min(max(height * 0.42, 6), 18, height)
        let ear = min(ear, height / 2)
        path.move(to: CGPoint(x: left - ear, y: 0))
        path.addQuadCurve(to: CGPoint(x: left, y: ear), control: CGPoint(x: left, y: 0))
        path.addLine(to: CGPoint(x: left, y: height - radius))
        path.addQuadCurve(to: CGPoint(x: left + radius, y: height), control: CGPoint(x: left, y: height))
        path.addLine(to: CGPoint(x: right - radius, y: height))
        path.addQuadCurve(to: CGPoint(x: right, y: height - radius), control: CGPoint(x: right, y: height))
        path.addLine(to: CGPoint(x: right, y: ear))
        path.addQuadCurve(to: CGPoint(x: right + ear, y: 0), control: CGPoint(x: right, y: 0))
        path.closeSubpath()
        return path
    }
}
