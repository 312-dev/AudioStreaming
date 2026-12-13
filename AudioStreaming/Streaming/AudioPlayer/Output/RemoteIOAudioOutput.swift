//
//  RemoteIOAudioOutput.swift
//  AudioStreaming
//

import AVFoundation
import OSLog

final class RemoteIOAudioOutput: AudioOutput {
    /// The output unit, replaced once `prepare` has created it.
    private(set) var unit = AVAudioUnit()

    private let renderProcessor: AudioPlayerRenderProcessor
    private let audioFormat: AVAudioFormat
    /// macOS: the device to play to, nil for the system default output.
    private let deviceID: UInt32?

    init(renderProcessor: AudioPlayerRenderProcessor, audioFormat: AVAudioFormat, deviceID: UInt32? = nil) {
        self.renderProcessor = renderProcessor
        self.audioFormat = audioFormat
        self.deviceID = deviceID
    }

    func prepare(onFailure: @escaping (AudioPlayerError) -> Void) {
        AVAudioUnit.createAudioUnit(with: componentDescription) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case let .success(unit):
                self.unit = unit
                self.selectDevice(on: unit)
                self.attachRenderCallback(on: unit)
            case let .failure(error):
                assertionFailure("couldn't create player unit: \(error)")
                onFailure(.audioSystemError(.playerNotFound))
            }
        }
    }

    func start() throws {
        try unit.auAudioUnit.allocateRenderResources()
        try unit.auAudioUnit.startHardware()
    }

    func pause() {
        unit.auAudioUnit.stopHardware()
    }

    func stop() {
        unit.auAudioUnit.stopHardware()
    }

    func flush() {
        // nothing to drop: audio is heard as soon as it's rendered
    }

    func notifyWhenHeard(_ block: @escaping () -> Void) {
        asyncOnMain(block)
    }

    func shutdown() {
        unit.auAudioUnit.stopHardware()
    }

    private var componentDescription: AudioComponentDescription {
        #if os(macOS)
        if deviceID != nil { return UnitDescriptions.halOutput }
        #endif
        return UnitDescriptions.output
    }

    /// Points a HAL output unit at `deviceID`. A device that refuses (gone, or not an output)
    /// leaves the unit on the system default output.
    private func selectDevice(on unit: AVAudioUnit) {
        #if os(macOS)
        guard var device = deviceID else { return }
        let status = AudioUnitSetProperty(unit.audioUnit,
                                          kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global,
                                          0,
                                          &device,
                                          UInt32(MemoryLayout<UInt32>.size))
        if status != noErr {
            Logger.error("couldn't select output device %@: %@",
                         category: .audioRendering,
                         args: String(device), String(status))
        }
        #endif
    }

    private func attachRenderCallback(on unit: AVAudioUnit) {
        if unit.auAudioUnit.inputBusses.count > 0 {
            do {
                try unit.auAudioUnit.inputBusses[0].setFormat(audioFormat)
            } catch {
                Logger.error("Player auAudioUnit inputbus failure %@",
                             category: .audioRendering,
                             args: error.localizedDescription)
            }
        }
        // set the max frames to render
        unit.auAudioUnit.maximumFramesToRender = maxFramesPerSlice

        // sets the render provider callback
        let renderProcessor = self.renderProcessor
        unit.auAudioUnit.outputProvider = { flags, _, inNumberFrames, inputBusNumber, inputData in
            guard inputBusNumber == 0 else { return noErr }
            return renderProcessor.render(inNumberFrames: inNumberFrames, ioData: inputData, flags: flags)
        }
    }
}
