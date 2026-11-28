import Foundation

/// A value as every slider and its number box keep it: rounded to the step, inside the range (every slider has a
/// number beside it that can be typed into and moved with the arrow keys).
public func stepped(_ v: Double, step: Double, in r: ClosedRange<Double>) -> Double {
    let x = (v / step).rounded() * step
    let clamped = min(r.upperBound, max(r.lowerBound, x))
    return (clamped * 1000).rounded() / 1000 // no 1.6000000000000001
}

/// One arrow press (or ten with shift): `n` steps from the value, inside the range.
public func nudge(_ v: Double, by n: Int, step: Double, in r: ClosedRange<Double>) -> Double {
    stepped(v + Double(n) * step, step: step, in: r)
}
