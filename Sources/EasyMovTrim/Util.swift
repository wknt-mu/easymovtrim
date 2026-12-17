import Foundation
import os

/// Lightweight lock usable from audio render threads (supports try-lock).
final class UnfairLock {
    private let pointer: UnsafeMutablePointer<os_unfair_lock>

    init() {
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
    }

    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }

    @inline(__always) func lock() { os_unfair_lock_lock(pointer) }
    @inline(__always) func unlock() { os_unfair_lock_unlock(pointer) }
    @inline(__always) func tryLock() -> Bool { os_unfair_lock_trylock(pointer) }

    @inline(__always) func withLock<R>(_ body: () throws -> R) rethrows -> R {
        lock()
        defer { unlock() }
        return try body()
    }
}

enum TimeFormat {
    /// 00:01:23.456
    static func timecode(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--:--.---" }
        // Work in whole milliseconds so 59.9996 never prints as "60.000".
        let ms = Int((max(0, seconds) * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// Parses "1:02:03.5", "2:03", "83.5", "1h2m3s" and "1時間2分3秒" (full-width characters too).
    static func parse(_ input: String) -> Double? {
        let half = input.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? input
        var text = half.lowercased().filter { !$0.isWhitespace }.replacingOccurrences(of: ",", with: ".")
        for (word, unit) in [("時間", "h"), ("時", "h"), ("分", "m"), ("秒", "s")] {
            text = text.replacingOccurrences(of: word, with: unit)
        }
        func number(_ part: Substring, allowFraction: Bool) -> Double? {
            guard !part.isEmpty, part.contains(where: { $0.isASCII && $0.isNumber }),
                  part.allSatisfy({ ($0.isASCII && $0.isNumber) || (allowFraction && $0 == ".") }),
                  part.filter({ $0 == "." }).count <= 1 else { return nil }
            return Double(part.hasPrefix(".") ? "0" + part : String(part))
        }

        if text.contains(where: { "hms".contains($0) }) {
            var total = 0.0
            var rest = Substring(text)
            for (unit, factor) in [("h", 3600.0), ("m", 60.0), ("s", 1.0)] {
                guard let idx = rest.firstIndex(of: Character(unit)) else { continue }
                guard let v = number(rest[..<idx], allowFraction: true) else { return nil }
                total += v * factor
                rest = rest[rest.index(after: idx)...]
            }
            if !rest.isEmpty {   // "1m30" means 1 min 30 s; anything after "s" or "h" is ambiguous
                guard text.contains("m"), !text.contains("s"), let v = number(rest, allowFraction: true) else { return nil }
                total += v
            }
            return total
        }

        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (i, part) in parts.enumerated() {
            guard let v = number(part, allowFraction: i == parts.count - 1) else { return nil }
            total = total * 60 + v
        }
        return total
    }

    /// Short label for rulers: 1:05 / 1:05.50 / 1:02:05
    static func short(_ seconds: Double, decimals: Int) -> String {
        let scale = decimals == 0 ? 1 : (decimals == 1 ? 10 : 100)
        let units = Int((max(0, seconds) * Double(scale)).rounded())
        let whole = units / scale
        let h = whole / 3600, m = whole / 60 % 60, s = whole % 60
        var label = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        if decimals > 0 { label += String(format: ".%0\(decimals)d", units % scale) }
        return label
    }
}

enum Decibel {
    static let silenceDB: Double = -60

    static func toLinear(_ db: Double) -> Float {
        db <= silenceDB ? 0 : Float(pow(10, db / 20))
    }

    static func fromLinear(_ value: Float) -> Float {
        value <= 0.000_001 ? -120 : 20 * log10(value)
    }
}

extension Comparable {
    func clamped(_ lower: Self, _ upper: Self) -> Self {
        min(max(self, lower), upper)
    }
}
