//
//  SeekIndex.swift
//  AudioStreaming
//

import Foundation

/// Known places of a stream: the byte offset at which a given unit of audio starts.
///
/// Units are samples for FLAC, whose frames carry their own sample number, and packets for MP3 and
/// ADTS, whose frames carry no number and can only be counted from a place already known.
/// Fills up as the stream is parsed, and from the tables some files carry, so that a seek
/// needs few requests and lands on the exact frame.
struct SeekIndex {
    struct Anchor: Equatable {
        let unit: Int64
        let byte: Int64
    }

    /// In ascending order of both unit and byte.
    private(set) var anchors: [Anchor] = []
    /// The least distance between anchors recorded while parsing, in units.
    private let spacing: Int64

    init(spacing: Int64) {
        self.spacing = max(1, spacing)
    }

    /// Adds a place. One that contradicts the places already known is dropped.
    mutating func add(_ anchor: Anchor) {
        let index = anchors.firstIndex { $0.unit >= anchor.unit } ?? anchors.count
        if index < anchors.count, anchors[index].unit == anchor.unit || anchors[index].byte <= anchor.byte { return }
        if index > 0, anchors[index - 1].byte >= anchor.byte { return }
        anchors.insert(anchor, at: index)
    }

    /// Adds a place reached by parsing, unless one just before it is known.
    mutating func addParsed(_ anchor: Anchor) {
        if let before = anchorBefore(anchor.unit), anchor.unit - before.unit < spacing { return }
        add(anchor)
    }

    /// The last known place at or before `unit`.
    func anchorBefore(_ unit: Int64) -> Anchor? {
        anchors.last { $0.unit <= unit }
    }

    private func anchorAfter(_ unit: Int64) -> Anchor? {
        anchors.first { $0.unit > unit }
    }

    /// Where to read next in the search for `target`.
    ///
    /// Starts at the nearest known place when that is within `reach`, and otherwise at a guess between
    /// the places known around the target, aimed `lead` units early since reading only goes forward.
    func nextByte(for target: Int64, lead: Int64, reach: Int64) -> Int64? {
        guard let before = anchorBefore(target) else { return nil }
        guard target - before.unit > reach, let after = anchorAfter(target) else { return before.byte }
        let aim = max(before.unit, target - lead)
        let share = Double(aim - before.unit) / Double(after.unit - before.unit)
        return before.byte + Int64(share * Double(after.byte - before.byte))
    }
}

/// The search for the frame of a requested time in a FLAC stream.
struct FlacSeek {
    /// The sample to resume on
    let target: Int64
    /// The byte offset last asked for
    var byte: Int64
    /// The requests made so far
    var requests = 1

    /// After this many requests, read forward from the nearest known place instead of guessing again.
    static let maxGuesses = 3
    /// How far ahead of the target a frame may be for the rest to be read and dropped, in seconds.
    static let reachSeconds = 4.0
    /// How early a guess is aimed, in seconds.
    static let leadSeconds = 1.0
}
