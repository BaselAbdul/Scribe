// S3 — Highest-risk spike.
//
// Question: can a locally self-signed, non-notarised .app obtain the macOS
// system-audio-capture TCC grant and actually receive audio from a Core Audio
// process tap?
//
// Must be launched via `open` so LaunchServices makes the .app itself the
// responsible process. If the binary is exec'd directly from a shell, Terminal
// becomes the responsible process and TCC denies without a prompt.
//
// `open` detaches stdout, so everything is logged to a file.

import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import os

// MARK: - File logging

let logURL = URL(fileURLWithPath: "/tmp/scribe-s3.log")
let logQueue = DispatchQueue(label: "log")
var logHandle: FileHandle = {
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    return try! FileHandle(forWritingTo: logURL)
}()

func log(_ items: Any...) {
    let line = items.map { "\($0)" }.joined(separator: " ")
    let stamped = "[\(Date().formatted(date: .omitted, time: .standard))] \(line)\n"
    logQueue.sync { logHandle.write(Data(stamped.utf8)) }
}

func fourCC(_ code: OSStatus) -> String {
    let n = UInt32(bitPattern: code)
    let bytes = [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]
    let printable = bytes.allSatisfy { $0 >= 32 && $0 < 127 }
    return printable ? "'\(String(decoding: bytes, as: UTF8.self))' (\(code))" : "\(code)"
}

// MARK: - Core Audio helpers

func systemAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector,
                               mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

func getProperty<T>(_ object: AudioObjectID,
                    _ selector: AudioObjectPropertySelector,
                    default def: T) -> T? {
    var addr = systemAddress(selector)
    var size = UInt32(MemoryLayout<T>.size)
    var value = def
    let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value)
    guard status == noErr else {
        log("   AudioObjectGetPropertyData failed for selector \(fourCC(OSStatus(bitPattern: selector))): \(fourCC(status))")
        return nil
    }
    return value
}

func deviceUID(_ device: AudioObjectID) -> String? {
    var addr = systemAddress(kAudioDevicePropertyDeviceUID)
    var size = UInt32(MemoryLayout<CFString?>.size)
    var cf: CFString? = nil
    let status = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &cf)
    guard status == noErr, let cf else { return nil }
    return cf as String
}

func deviceName(_ device: AudioObjectID) -> String {
    var addr = systemAddress(kAudioObjectPropertyName)
    var size = UInt32(MemoryLayout<CFString?>.size)
    var cf: CFString? = nil
    guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &cf) == noErr,
          let cf else { return "<unknown>" }
    return cf as String
}

// MARK: - The spike

final class TapProbe {
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    // Written from the realtime IOProc thread, read from main. Atomics only.
    let callbackCount = OSAllocatedUnfairLock(initialState: CallbackStats())

    struct CallbackStats {
        var count = 0
        var totalFrames = 0
        var nonSilentFrames = 0
        var peak: Float = 0
        var firstBufferChannels = 0
    }

    func run() -> Bool {
        log("=== S3 process tap probe ===")
        log("pid            :", ProcessInfo.processInfo.processIdentifier)
        log("bundle id      :", Bundle.main.bundleIdentifier ?? "<nil>")
        log("bundle path    :", Bundle.main.bundlePath)
        log("responsible    : (launched via `open` => should be Scribe itself)")

        // 1. Default output device — needed as the aggregate's main sub-device.
        guard let outputDevice: AudioObjectID = getProperty(AudioObjectID(kAudioObjectSystemObject),
                                                            kAudioHardwarePropertyDefaultOutputDevice,
                                                            default: AudioObjectID(kAudioObjectUnknown)),
              outputDevice != kAudioObjectUnknown,
              let outputUID = deviceUID(outputDevice) else {
            log("FAIL: no default output device")
            return false
        }
        log("output device  : \(deviceName(outputDevice)) [\(outputUID)] id=\(outputDevice)")

        // 2. Global tap, excluding nothing => capture everything the machine plays.
        //    muteBehavior = .unmuted so the user still hears their meeting.
        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tapDescription.uuid = UUID()
        tapDescription.muteBehavior = .unmuted
        tapDescription.name = "Scribe S3 Probe Tap"
        tapDescription.isPrivate = true
        log("tap uuid       :", tapDescription.uuid.uuidString)

        // 3. THE moment of truth: this is what triggers the TCC prompt for
        //    "System Audio Recording" and fails with 'priv'/-4 if denied.
        log("calling AudioHardwareCreateProcessTap …")
        let createStatus = AudioHardwareCreateProcessTap(tapDescription, &tapID)
        log("AudioHardwareCreateProcessTap ->", fourCC(createStatus), "tapID=\(tapID)")
        guard createStatus == noErr, tapID != kAudioObjectUnknown else {
            log("FAIL: could not create process tap. Permission denied or unsupported.")
            return false
        }

        // 4. Tap format via kAudioTapPropertyFormat.
        var formatAddr = systemAddress(kAudioTapPropertyFormat)
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var asbd = AudioStreamBasicDescription()
        let fmtStatus = AudioObjectGetPropertyData(tapID, &formatAddr, 0, nil, &asbdSize, &asbd)
        log("kAudioTapPropertyFormat ->", fourCC(fmtStatus))
        guard fmtStatus == noErr else {
            log("FAIL: no tap format")
            teardown()
            return false
        }
        log("tap format     : \(asbd.mSampleRate) Hz, \(asbd.mChannelsPerFrame) ch, "
            + "bits=\(asbd.mBitsPerChannel), flags=\(asbd.mFormatFlags), "
            + "fmtID=\(fourCC(OSStatus(bitPattern: asbd.mFormatID))), "
            + "bytesPerFrame=\(asbd.mBytesPerFrame)")

        // 5. Private aggregate device wrapping output device + tap.
        let aggUID = "com.scribe.s3.aggregate.\(UUID().uuidString)"
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Scribe S3 Aggregate",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID],
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                ],
            ],
        ]
        let aggStatus = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        log("AudioHardwareCreateAggregateDevice ->", fourCC(aggStatus), "aggID=\(aggregateID)")
        guard aggStatus == noErr, aggregateID != kAudioObjectUnknown else {
            log("FAIL: could not create aggregate device")
            teardown()
            return false
        }

        // 6. IOProc DIRECTLY on the aggregate device. Deliberately not through
        //    AVAudioEngine: setting kAudioOutputUnitProperty_CurrentDevice to an
        //    aggregate-with-tap returns noErr but the engine keeps reading the
        //    default input device instead.
        let lock = callbackCount
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) {
            _, inInputData, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(
                UnsafeMutablePointer(mutating: inInputData))
            var frames = 0
            var nonSilent = 0
            var peak: Float = 0
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                let samples = data.assumingMemoryBound(to: Float.self)
                frames += count
                for i in 0..<count {
                    let v = abs(samples[i])
                    if v > 0.0001 { nonSilent += 1 }
                    if v > peak { peak = v }
                }
            }
            lock.withLock { stats in
                stats.count += 1
                stats.totalFrames += frames
                stats.nonSilentFrames += nonSilent
                stats.peak = max(stats.peak, peak)
                if stats.firstBufferChannels == 0 { stats.firstBufferChannels = buffers.count }
            }
        }
        log("AudioDeviceCreateIOProcIDWithBlock ->", fourCC(ioStatus))
        guard ioStatus == noErr, let ioProcID else {
            log("FAIL: could not create IOProc")
            teardown()
            return false
        }

        let startStatus = AudioDeviceStart(aggregateID, ioProcID)
        log("AudioDeviceStart ->", fourCC(startStatus))
        guard startStatus == noErr else {
            log("FAIL: could not start aggregate device")
            teardown()
            return false
        }

        log("--- capturing for 6 s (play some audio!) ---")
        Thread.sleep(forTimeInterval: 6.0)

        let stats = lock.withLock { $0 }
        log("IOProc callbacks     :", stats.count)
        log("buffers per callback :", stats.firstBufferChannels)
        log("total float samples  :", stats.totalFrames)
        log("non-silent samples   :", stats.nonSilentFrames)
        log("peak amplitude       :", stats.peak)

        teardown()

        let ok = stats.count > 0
        log(ok ? "RESULT: PASS — non-zero IOProc callback count."
               : "RESULT: FAIL — tap created but IOProc never fired.")
        if ok && stats.nonSilentFrames == 0 {
            log("NOTE: callbacks fired but everything was silence — nothing was playing.")
        }
        return ok
    }

    func teardown() {
        // Order matters: IOProc, then aggregate device, then tap.
        if let ioProcID, aggregateID != kAudioObjectUnknown {
            log("AudioDeviceStop ->", fourCC(AudioDeviceStop(aggregateID, ioProcID)))
            log("AudioDeviceDestroyIOProcID ->",
                fourCC(AudioDeviceDestroyIOProcID(aggregateID, ioProcID)))
            self.ioProcID = nil
        }
        if aggregateID != kAudioObjectUnknown {
            log("AudioHardwareDestroyAggregateDevice ->",
                fourCC(AudioHardwareDestroyAggregateDevice(aggregateID)))
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            log("AudioHardwareDestroyProcessTap ->",
                fourCC(AudioHardwareDestroyProcessTap(tapID)))
            tapID = kAudioObjectUnknown
        }
    }
}

// MARK: - App shell

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.global().async {
            let ok = TapProbe().run()
            log("exiting with", ok ? 0 : 1)
            logQueue.sync { try? logHandle.synchronize() }
            exit(ok ? 0 : 1)
        }
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
