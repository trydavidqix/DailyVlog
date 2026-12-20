// Synthetic 48 kHz reference. This file belongs to the test targets only.
import Foundation
import XCTest

enum SyncProbe {
    static let rate = 48_000
    static let tolerance = 48 // One millisecond for the controlled synthetic signal.

    /// Four fixed high bits distinguish a real tick zero from an unmarked picture.
    static func word(_ tick: Int) -> Int {
        precondition((0..<4096).contains(tick))
        return 0xA000 | tick
    }

    static func identity(_ cells: [UInt8]) -> Int? {
        guard cells.count == 16 else { return nil }
        var code = 0
        for (index, value) in cells.enumerated() {
            if value > 180 { code |= 1 << index }
            else if value >= 75 { return nil }
        }
        return code >> 12 == 10 ? code & 4095 : nil
    }

    /// The input depends only on the capture sample index, never on a rounded timestamp.
    static func sample(_ index: Int) -> Float {
        var chip = UInt32(index / 4) &* 0x9E3779B9
        chip ^= chip >> 16
        chip &*= 0x85EBCA6B
        return Float(Int(chip >> 24) - 128) / 512
    }

    /// Positive lag means late audio. Missing/weak markers must not report zero.
    static func lag(in pcm: [Float], at center: Int, firstSample: Int = 0) -> Int? {
        let start = center - 128
        let expected = start - firstSample
        guard start >= 0, expected >= 256, expected + 512 <= pcm.count else { return nil }
        let reference = (start..<(start + 256)).map(sample)
        var best = -Float.infinity
        var position = 0
        for offset in (expected - 256)...(expected + 256) {
            var dot: Float = 0
            for i in reference.indices { dot += pcm[offset + i] * reference[i] }
            if dot > best { best = dot; position = offset }
        }
        let energy = reference.reduce(Float.zero) { $0 + $1 * $1 }
        let measured = pcm[position..<(position + 256)].reduce(Float.zero) { $0 + $1 * $1 }
        guard measured > 0, best >= 0.65 * sqrt(energy * measured) else { return nil }
        return position - expected
    }

    struct Coverage {
        private(set) var end = 0
        private(set) var frames = 0
        private(set) var gaps = 0
        private(set) var overlaps = 0

        mutating func add(start: Int, count: Int) {
            gaps += max(0, start - end)
            overlaps += max(0, min(count, end - start))
            frames += max(0, start + count - max(end, start))
            end = max(end, start + count)
        }
    }
}

final class SyncProbeTests: XCTestCase {
    func testFrameIdentityRejectsSameParityRepeatAndMissingStart() {
        func decode(_ tick: Int) -> Int? {
            let code = SyncProbe.word(tick)
            return SyncProbe.identity((0..<16).map { code & (1 << $0) == 0 ? 17 : 234 })
        }
        for tick in 0..<3960 { XCTAssertEqual(decode(tick), tick) }
        XCTAssertNotEqual(decode(2), 4)
        XCTAssertNotEqual(decode(2), 0)
        XCTAssertNil(SyncProbe.identity(Array(repeating: 0, count: 16)))
        XCTAssertNil(SyncProbe.identity(Array(repeating: 128, count: 16)))
    }

    func testSignedLagAndMissingMarkers() {
        for lag in [-156, -49, 0, 49, 156] {
            let pcm: [Float] = (0..<4800).map { i in
                let source = i - lag
                return source < 0 ? 0 : SyncProbe.sample(source) * 0.4
            }
            for center in [800, 2400, 4000] {
                XCTAssertEqual(SyncProbe.lag(in: pcm, at: center), lag)
            }
        }
        XCTAssertNil(SyncProbe.lag(in: Array(repeating: 0, count: 1600), at: 800))
        XCTAssertNil(SyncProbe.lag(in: [], at: 800))
        let padded = Array(repeating: Float.zero, count: 1024) + (0..<1600).map(SyncProbe.sample)
        XCTAssertEqual(SyncProbe.lag(in: padded, at: 800, firstSample: -1024), 0)
    }

    func testPCMAccountingDoesNotCancelOppositeErrors() {
        for seconds in [65, 66] {
            var coverage = SyncProbe.Coverage()
            for tick in 0..<(seconds * 30) { coverage.add(start: tick * 1600, count: 1600) }
            XCTAssertEqual(coverage.frames, seconds * 48_000)
            XCTAssertEqual(coverage.end, seconds * 48_000)
            XCTAssertEqual(coverage.overlaps + coverage.gaps, 0)
        }
        var uneven = SyncProbe.Coverage()
        for start in [0, 1599, 3200] { uneven.add(start: start, count: 1600) }
        XCTAssertEqual(uneven.overlaps, 1)
        XCTAssertEqual(uneven.gaps, 1)
        XCTAssertEqual(uneven.frames, 4799)
        XCTAssertEqual(uneven.end, 4800)
    }
}
