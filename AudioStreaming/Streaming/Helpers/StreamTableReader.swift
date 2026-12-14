//
//  StreamTableReader.swift
//  AudioStreaming
//

import Foundation

/// Picks the seek table of a FLAC file, or the Xing or Info tag of an MP3, out of the first bytes of a
/// stream. `AudioFileStream` reads both formats but does not hand these out.
struct StreamTableReader {
    /// A FLAC seek point: the frame starting at `sample` is `offset` bytes after the first frame.
    struct SeekPoint: Equatable {
        let sample: Int64
        let offset: Int64
    }

    struct XingTag: Equatable {
        /// "Xing" marks a variable bitrate file, "Info" a constant one.
        let isVariable: Bool
        let frames: Int64?
        let bytes: Int64?
        /// 100 values: the share of `bytes`, out of 256, at each percent of the duration.
        let table: [UInt8]?

        /// The byte offset, from the tag's own frame, of the given share of the duration. The table
        /// is coarse: expect it to be off by up to a percent of the song.
        func byteOffset(atShare share: Double) -> Int64? {
            guard let table, table.count == 100, let bytes else { return nil }
            let percent = min(max(share, 0), 1) * 100
            let index = min(Int(percent), 99)
            let start = Double(table[index])
            let end = index < 99 ? Double(table[index + 1]) : 256
            return Int64((start + (end - start) * (percent - Double(index))) / 256 * Double(bytes))
        }
    }

    private(set) var flacTotalSamples: Int64?
    private(set) var flacSeekPoints: [SeekPoint] = []
    private(set) var xing: XingTag?
    private(set) var isFinished = false

    private enum Stage { case magic, flacBlock, mp3Frame }
    private var stage = Stage.magic
    private var pending = Data()
    /// Bytes still to pass over: a tag or a metadata block of no interest, such as a cover.
    private var skip = 0

    /// A block this large is not a seek table worth keeping.
    private static let largestTable = 1 << 20
    /// The first MP3 frame holds its tag within this many bytes.
    private static let mp3TagLength = 200

    /// Reads the next bytes of the stream, from its first one on.
    mutating func read(_ data: Data) {
        guard !isFinished else { return }
        pending.append(data)
        while !isFinished, step() {}
        if isFinished { pending = Data() }
    }

    /// Returns false when more bytes are needed.
    private mutating func step() -> Bool {
        if skip > 0 {
            let count = min(skip, pending.count)
            pending = Data(pending.dropFirst(count))
            skip -= count
            return skip == 0
        }
        let bytes = [UInt8](pending.prefix(Self.mp3TagLength))
        switch stage {
        case .magic:
            guard bytes.count >= 10 else { return false }
            if bytes.starts(with: Array("fLaC".utf8)) {
                skip = 4
                stage = .flacBlock
            } else if bytes.starts(with: Array("ID3".utf8)) {
                let size = bytes[6 ..< 10].reduce(0) { $0 << 7 | Int($1 & 0x7F) }
                skip = 10 + size + (bytes[5] & 0x10 != 0 ? 10 : 0)
            } else {
                stage = .mp3Frame
            }
        case .flacBlock:
            guard bytes.count >= 4 else { return false }
            let isLast = bytes[0] & 0x80 != 0
            let type = bytes[0] & 0x7F
            let length = Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
            if type == 0 || type == 3, length <= Self.largestTable {
                guard pending.count >= 4 + length else { return false }
                let block = [UInt8](pending.dropFirst(4).prefix(length))
                if type == 0 { readStreamInfo(block) } else { readSeekTable(block) }
            }
            skip = 4 + length
            isFinished = isLast
        case .mp3Frame:
            // zeros can pad an ID3 tag
            if bytes.first == 0 {
                skip = pending.prefix { $0 == 0 }.count
                return true
            }
            guard bytes.count >= Self.mp3TagLength else { return false }
            readXing(bytes)
            isFinished = true
        }
        return true
    }

    private static func number(_ bytes: ArraySlice<UInt8>) -> Int64 {
        bytes.reduce(0) { $0 << 8 | Int64($1) }
    }

    private mutating func readStreamInfo(_ block: [UInt8]) {
        guard block.count >= 18 else { return }
        let total = Int64(block[13] & 0x0F) << 32 | Self.number(block[14 ..< 18])
        if total > 0 { flacTotalSamples = total }
    }

    private mutating func readSeekTable(_ block: [UInt8]) {
        for start in stride(from: 0, to: block.count - 17, by: 18) {
            // an unused point has all bits of its sample number set
            guard block[start] & 0x80 == 0, block[start + 8] & 0x80 == 0 else { continue }
            flacSeekPoints.append(SeekPoint(sample: Self.number(block[start ..< start + 8]),
                                            offset: Self.number(block[start + 8 ..< start + 16])))
        }
    }

    private mutating func readXing(_ bytes: [UInt8]) {
        guard bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0 else { return }
        let isMPEG1 = bytes[1] & 0x18 == 0x18
        let isMono = bytes[3] >> 6 == 3
        let start = 4 + (isMPEG1 ? (isMono ? 17 : 32) : (isMono ? 9 : 17))
        let name = Array(bytes[start ..< start + 4])
        let isVariable = name == Array("Xing".utf8)
        guard isVariable || name == Array("Info".utf8) else { return }
        let flags = bytes[start + 7]
        var at = start + 8
        func next(_ count: Int) -> ArraySlice<UInt8> {
            defer { at += count }
            return bytes[at ..< at + count]
        }
        let frames = flags & 1 != 0 ? Self.number(next(4)) : nil
        let size = flags & 2 != 0 ? Self.number(next(4)) : nil
        let table = flags & 4 != 0 ? Array(next(100)) : nil
        xing = XingTag(isVariable: isVariable, frames: frames, bytes: size, table: table)
    }
}
