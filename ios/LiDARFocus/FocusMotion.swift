import Foundation

/// A latest-target trajectory, with continuous velocity and damped arrival.
/// The first target cannot be eased from an unknown physical motor position.
struct FocusMotion {
    private(set) var position: Double?
    private(set) var velocity = 0.0
    private var previousTime: TimeInterval?

    mutating func reset() { self = FocusMotion() }

    mutating func next(target: Int, range: ClosedRange<Int>, time: TimeInterval) -> Int {
        let goal = Double(min(max(target, range.lowerBound), range.upperBound))
        guard var current = position, let previousTime else {
            position = goal
            self.previousTime = time
            return Int(goal)
        }
        // Never replay elapsed time after a stalled run loop or Bluetooth link.
        var remaining = min(max(time - previousTime, 0), 0.05)
        self.previousTime = time
        let speed = Double(max(1, range.upperBound - range.lowerBound)) * 2
        let smoothTime = 0.18
        let omega = 2 / smoothTime
        while remaining > 0 {
            let dt = min(remaining, 1 / 120.0)
            remaining -= dt
            let change = min(max(current - goal, -speed * smoothTime), speed * smoothTime)
            let localGoal = current - change
            let temp = (velocity + omega * change) * dt
            let decay = exp(-omega * dt)
            velocity = min(max((velocity - omega * temp) * decay, -speed), speed)
            let next = localGoal + (change + temp) * decay
            if (goal - current) * (goal - next) < 0 {
                current = goal
                velocity = 0
            } else { current = next }
            let bounded = min(max(current, Double(range.lowerBound)), Double(range.upperBound))
            if bounded != current { velocity = 0 }
            current = bounded
        }
        if abs(current - goal) < 0.25 && abs(velocity) < 2 { current = goal; velocity = 0 }
        position = current
        return Int(current.rounded())
    }

    func settled(at target: Int) -> Bool { position == Double(target) && velocity == 0 }
}
