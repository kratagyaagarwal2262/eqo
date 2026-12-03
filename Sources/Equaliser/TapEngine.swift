import CoreAudio
import EQCore
import Foundation

/// Routes all system audio through the EQ and out to one real output device.
///
/// 1. A global process tap captures every app's output (except ours) and, while we are
///    reading it, mutes the original so you don't hear it twice.
/// 2. A private aggregate device pairs that tap (as input) with the real output device.
/// 3. An IO callback on the aggregate filters tap audio straight into the device's output.
///
/// The tap and aggregate are private to this process, so macOS removes them if the app
/// quits or crashes, and audio falls back to playing unprocessed.
final class TapEngine {
    static let aggregateUIDPrefix = "local.equaliser.aggregate."

    let processor = EQProcessor()

    private(set) var isRunning = false
    private(set) var sampleRate: Double = 48000

    var chain = EQChain() {
        didSet {
            guard chain != oldValue else { return }
            processor.update(chain: chain, sampleRate: sampleRate)
        }
    }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    func start(output device: AudioOutputDevice) throws {
        stop()
        do {
            let ownProcess = HAL.processObject(for: getpid())
            let excluded = ownProcess == kAudioObjectUnknown ? [] : [ownProcess]

            let tap = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
            tap.uuid = UUID()
            tap.name = "eqo"
            tap.isPrivate = true
            tap.muteBehavior = .mutedWhenTapped
            try check(AudioHardwareCreateProcessTap(tap, &tapID), "Creating the system audio tap")

            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "eqo Output",
                kAudioAggregateDeviceUIDKey: Self.aggregateUIDPrefix + UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: device.uid,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: device.uid]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tap.uuid.uuidString,
                ]],
            ]
            try check(
                AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID),
                "Creating the output device for \(device.name)"
            )

            sampleRate = HAL.nominalSampleRate(aggregateID) ?? HAL.nominalSampleRate(device.id) ?? 48000
            processor.update(chain: chain, sampleRate: sampleRate)
            processor.reset()

            // The aggregate's inputs are the output device's own inputs (a headset mic, say)
            // followed by the tap, so the tap is always the last input stream.
            let inputStreams = HAL.streamChannelCounts(aggregateID, scope: kAudioObjectPropertyScopeInput)
            processor.inputBufferOffset = max(inputStreams.count - 1, 0)

            let processor = self.processor
            // A nil queue runs the block directly on the HAL's real-time IO thread.
            try check(
                AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, input, _, output, _ in
                    processor.process(input: input, output: output)
                },
                "Creating the audio callback"
            )
            if inputStreams.count > 1, let ioProcID {
                // Don't open the device's mic: no mic-in-use indicator, no microphone permission,
                // and Bluetooth headsets stay in high-quality mode instead of call mode.
                let onlyTap = inputStreams.indices.map { $0 == inputStreams.count - 1 }
                try? HAL.setInputStreamUsage(aggregateID, ioProc: ioProcID, enabled: onlyTap)
            }
            try check(AudioDeviceStart(aggregateID, ioProcID), "Starting audio on \(device.name)")
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        isRunning = false
    }

    deinit { stop() }
}
