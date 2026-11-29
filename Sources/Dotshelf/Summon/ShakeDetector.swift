import Foundation

/// Tells a shake from ordinary dragging: the pointer going back and forth several times, quickly.
///
/// A plain value with no clock of its own, so it can be fed made-up movements and checked.
struct ShakeDetector {
    /// 0 needs a hard shake, 1 a slight one.
    var sensitivity: Double = 0.5

    init(sensitivity: Double = 0.5) {
        self.sensitivity = sensitivity
    }

    /// How far the pointer must travel each way, in points.
    var stroke: Double { 100 - 70 * min(max(sensitivity, 0), 1) }
    /// Turns needed, and the time they must fall within.
    static let turns = 3
    static let window: TimeInterval = 0.9

    private struct Axis {
        var direction = 0.0
        var extreme = 0.0
        var lastTurn = 0.0
        var started = false
        var turns: [TimeInterval] = []

        /// Follows the pointer along one axis. True when a turn was just counted.
        mutating func feed(_ value: Double, at time: TimeInterval, stroke: Double) -> Bool {
            guard started else {
                started = true
                extreme = value
                lastTurn = value
                return false
            }
            if direction == 0 {
                if abs(value - extreme) >= stroke * 0.5 {
                    direction = value > extreme ? 1 : -1
                    lastTurn = extreme
                    extreme = value
                }
                return false
            }
            if (value - extreme) * direction > 0 {
                extreme = value
                return false
            }
            // Coming back: a turn once it has come back far enough, if the way out was long enough too.
            guard abs(value - extreme) >= stroke else { return false }
            let out = abs(extreme - lastTurn)
            lastTurn = extreme
            direction = -direction
            extreme = value
            guard out >= stroke else {
                turns.removeAll()
                return false
            }
            turns.append(time)
            turns.removeAll { time - $0 > ShakeDetector.window }
            return true
        }
    }

    private var x = Axis()
    private var y = Axis()

    mutating func reset() {
        x = Axis()
        y = Axis()
    }

    /// Takes the pointer's place at a moment. True when that completes a shake; the detector starts over then.
    mutating func feed(x px: Double, y py: Double, at time: TimeInterval) -> Bool {
        let turnedX = x.feed(px, at: time, stroke: stroke)
        let turnedY = y.feed(py, at: time, stroke: stroke)
        if (turnedX && x.turns.count >= Self.turns) || (turnedY && y.turns.count >= Self.turns) {
            reset()
            return true
        }
        return false
    }
}
