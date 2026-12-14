import XCTest
@testable import AudioStreaming

/// A seek in a variable bitrate stream resumes on the requested frame and reports it, however bytes
/// and time run apart. The fixtures are 12 s of noise: 10 s quiet, 2 s loud.
final class ExactSeekTests: XCTestCase {
    private static let noise: [Float] = {
        var state = 1
        func noise(_ level: Int) -> Int {
            state = (state * 1_103_515_245 + 12345) & 0x7FFF_FFFF
            return (state >> 12) % (2 * level + 1) - level
        }
        var before = 0, after = noise(300)
        return (0 ..< 12 * 44100).map { index in
            guard index < 10 * 44100 else { return Float(noise(12000)) / 32768 }
            let step = index % 16
            let value = (before * (16 - step) + after * step) >> 4
            if step == 15 { (before, after) = (after, noise(300)) }
            return Float(value) / 32768
        }
    }()

    /// The frame of the noise that `frames` start on, searched around `expected`.
    private func start(of frames: [Float], near expected: Int, within range: Int = 1000) -> (frame: Int, match: Float) {
        // past the first frames, which a lossy decoder still settles in
        let skip = 4000, length = 2048
        var best = (frame: Int.min, match: -Float.infinity)
        for start in max(0, expected - range) ... expected + range {
            var dot: Float = 0, a: Float = 0, b: Float = 0
            for index in stride(from: skip, to: skip + length, by: 1) where start + index < Self.noise.count && index * 2 < frames.count {
                let x = frames[index * 2], y = Self.noise[start + index]
                dot += x * y; a += x * x; b += y * y
            }
            let match = a > 0 && b > 0 ? dot / (a * b).squareRoot() : 0
            if match > best.match { best = (start, match) }
        }
        return best
    }

    private func check(_ name: String, time: Double, requests: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        let harness = DecodeHarness(bufferSeconds: 15, assumeEncoderDelay: true)
        let frames = try harness.decode([name], seek: (time: time, afterBytes: 16384))
        let entry = try XCTUnwrap(harness.lastEntry)
        let target = Int((time * 44100).rounded())
        let found = start(of: frames, near: target)
        XCTAssertGreaterThan(found.match, 0.5, "\(name) at \(time): the audio isn't near the target", file: file, line: line)
        XCTAssertEqual(found.frame, target, accuracy: 1, "\(name) at \(time): first frame heard", file: file, line: line)
        XCTAssertEqual(entry.seekTime, time, accuracy: 0.0001, "\(name) at \(time): position reported", file: file, line: line)
        XCTAssertLessThanOrEqual(harness.lastSeeks.count, requests, "\(name) at \(time): \(harness.lastSeeks)", file: file, line: line)
        XCTAssertTrue(harness.raisedErrors.isEmpty, "errors: \(harness.raisedErrors)", file: file, line: line)
    }

    func testFlacWithoutASeekTable() throws {
        for time in [2.5, 6, 9, 10.5, 11.5] { try check("noise.flac", time: time, requests: 4) }
    }

    func testFlacWithASeekTableTakesOneRequest() throws {
        for time in [2.5, 6, 9, 10.5, 11.5] { try check("noise-seektable.flac", time: time, requests: 1) }
    }

    func testVariableBitrateMP3() throws {
        for name in ["noise-vbr.mp3", "noise-vbr-untagged.mp3"] {
            for time in [2.5, 6, 9, 10.5] { try check(name, time: time, requests: 1) }
        }
    }

    // MARK: Tables and index

    func testReadsTheFlacTables() throws {
        var reader = StreamTableReader()
        let data = try GaplessFixture.data("noise-seektable.flac")
        // in small pieces, as a network delivers them
        for start in stride(from: 0, to: 16384, by: 7) { reader.read(data.subdata(in: start ..< min(start + 7, data.count))) }
        XCTAssertTrue(reader.isFinished)
        XCTAssertEqual(reader.flacTotalSamples, 12 * 44100)
        XCTAssertEqual(reader.flacSeekPoints.count, 6)
        XCTAssertEqual(reader.flacSeekPoints.first, .init(sample: 0, offset: 0))
    }

    func testReadsTheXingTag() throws {
        var reader = StreamTableReader()
        reader.read(try GaplessFixture.data("noise-vbr.mp3"))
        let tag = try XCTUnwrap(reader.xing)
        XCTAssertTrue(tag.isVariable)
        XCTAssertEqual(Double(tag.frames ?? 0) * 1152 / 44100, 12, accuracy: 0.1)
        let half = try XCTUnwrap(tag.byteOffset(atShare: 0.5)), bytes = try XCTUnwrap(tag.bytes)
        XCTAssertLessThan(half, bytes / 2, "the quiet half is the smaller one")

        var constant = StreamTableReader()
        constant.read(try GaplessFixture.data("mp3-tagged.mp3"))
        XCTAssertEqual(constant.xing?.isVariable, false)
    }

    func testIndexStartsAtANearbyPlaceAndGuessesBetweenFarOnes() {
        var index = SeekIndex(spacing: 10)
        index.add(.init(unit: 0, byte: 100))
        index.add(.init(unit: 1000, byte: 2100))
        XCTAssertEqual(index.nextByte(for: 30, lead: 10, reach: 50), 100)
        XCTAssertEqual(index.nextByte(for: 500, lead: 10, reach: 50), 100 + 490 * 2)
        // a place that contradicts the others is not believed
        index.add(.init(unit: 500, byte: 3000))
        XCTAssertEqual(index.anchors.count, 2)
    }
}
