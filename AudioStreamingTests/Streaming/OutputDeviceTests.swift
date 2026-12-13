#if os(macOS)
import AVFoundation
import CoreAudio
import XCTest
@testable import AudioStreaming

/// macOS: `outputDeviceID` plays the RemoteIO output to a chosen CoreAudio device.
final class OutputDeviceTests: XCTestCase {
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: true)!

    func testTheConfigurationKeepsTheDeviceThroughNormalisation() {
        XCTAssertNil(AudioPlayerConfiguration().normalizeValues().outputDeviceID)
        XCTAssertEqual(AudioPlayerConfiguration(outputDeviceID: 42).normalizeValues().outputDeviceID, 42)
    }

    func testWithoutADeviceTheOutputFollowsTheSystemDefault() throws {
        let unit = try preparedUnit(deviceID: nil)
        XCTAssertEqual(unit.audioComponentDescription.componentSubType, kAudioUnitSubType_DefaultOutput)
    }

    func testAChosenDeviceIsSetOnAHALOutputUnit() throws {
        let device = try XCTUnwrap(Self.outputDevices().first, "no output device on this machine")
        let unit = try preparedUnit(deviceID: device)
        XCTAssertEqual(unit.audioComponentDescription.componentSubType, kAudioUnitSubType_HALOutput)
        XCTAssertEqual(try currentDevice(of: unit), device)
    }

    /// Selects a device other than the system default: a private aggregate device wrapping the
    /// default output, created for the test, so a single-output machine can run it too.
    func testANonDefaultDeviceIsSelected() throws {
        let fallback = try XCTUnwrap(Self.defaultOutputDevice())
        let uid = try XCTUnwrap(Self.uid(of: fallback))
        let description: [String: Any] = [
            kAudioAggregateDeviceUIDKey: "audiostreaming.tests.output-device",
            kAudioAggregateDeviceNameKey: "AudioStreaming test output",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceMainSubDeviceKey: uid,
        ]
        var aggregate = AudioObjectID(0)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate)
        guard status == noErr else { throw XCTSkip("couldn't create an aggregate device: \(status)") }
        defer { AudioHardwareDestroyAggregateDevice(aggregate) }
        XCTAssertNotEqual(aggregate, fallback)

        XCTAssertEqual(try currentDevice(of: try preparedUnit(deviceID: aggregate)), aggregate)
    }

    // MARK: - Helpers

    private func preparedUnit(deviceID: UInt32?) throws -> AVAudioUnit {
        let processor = AudioPlayerRenderProcessor(
            playerContext: AudioPlayerContext(),
            rendererContext: AudioRendererContext(configuration: .default, outputAudioFormat: format),
            outputAudioFormat: format.basicStreamDescription
        )
        let output = RemoteIOAudioOutput(renderProcessor: processor, audioFormat: format, deviceID: deviceID)
        let prepared = expectation(description: "unit created")
        output.prepare { _ in }
        // createAudioUnit completes asynchronously for out-of-process units; poll the main queue.
        let deadline = Date().addingTimeInterval(5)
        func check() {
            if output.unit.audioComponentDescription.componentType == kAudioUnitType_Output {
                prepared.fulfill()
            } else if Date() < deadline {
                DispatchQueue.main.async(execute: check)
            }
        }
        check()
        wait(for: [prepared], timeout: 5)
        return output.unit
    }

    private func currentDevice(of unit: AVAudioUnit) throws -> UInt32 {
        var device = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioUnitGetProperty(unit.audioUnit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &device, &size)
        XCTAssertEqual(status, noErr)
        return device
    }

    private static func uid(of device: UInt32) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    private static func defaultOutputDevice() -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
        else { return nil }
        return device
    }

    private static func outputDevices() -> [UInt32] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids.filter { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioObjectPropertyScopeOutput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize = UInt32(0)
            return AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr && streamSize > 0
        }
    }
}
#endif
