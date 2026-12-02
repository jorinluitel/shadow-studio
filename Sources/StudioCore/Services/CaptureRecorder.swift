#if os(macOS)
import AVFoundation
import Foundation

/// Records from a chosen microphone. AVAudioEngine can't switch its input
/// to a device other than the system default reliably (it starts but
/// delivers no audio), so a capture session is used for chosen devices.
final class CaptureRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "ShadowStudio.capture", qos: .userInitiated)
    private let format: AVAudioFormat
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void

    init(deviceUID: String, format: AVAudioFormat, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        guard let device = AVCaptureDevice(uniqueID: deviceUID) else { throw StudioAudioError.noInputDevice }
        self.format = format
        self.onBuffer = onBuffer
        super.init()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw StudioAudioError.noInputDevice }
        session.addInput(input)
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: true,
            AVLinearPCMIsBigEndianKey: false,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
    }

    func start() { session.startRunning() }

    func stop() {
        session.stopRunning()
        queue.sync {}  // let a buffer in flight finish before the file closes
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
        ) == noErr else { return }
        onBuffer(buffer)
    }
}
#endif
