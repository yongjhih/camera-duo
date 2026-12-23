import AVFoundation
import Foundation
import SpatiallyCore

public enum RouteACaptureError: Error, LocalizedError {
    case requiresIOS18
    case dualWideCameraUnavailable
    case spatialFormatUnavailable

    public var errorDescription: String? {
        switch self {
        case .requiresIOS18:
            return "Route A official Spatial Video API requires iOS 18.0+ and Xcode 16 SDK."
        case .dualWideCameraUnavailable:
            return "Built-in Dual Wide camera (Wide + Ultra-Wide) is not available on this device."
        case .spatialFormatUnavailable:
            return "No active camera format supports Apple native spatial video capture."
        }
    }
}

/// Route A: Apple iOS 18+ official high-level spatial video capture (`AVCaptureMovieFileOutput`).
/// System handles dual-lens optical alignment, distortion correction, and MV-HEVC muxing automatically.
/// Compiles cleanly under both Xcode 15.3 (iOS 17.4 SDK) and Xcode 16+ (iOS 18 SDK).
public final class RouteASpatialCaptureEngine: NSObject {
    public let session = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var completionHandler: ((Result<URL, Error>) -> Void)?

    public static var isRuntimeSupported: Bool {
        #if compiler(>=6.0)
        if #available(iOS 18.0, *) {
            return true
        }
        #endif
        return false
    }

    public func configure(profile: SpatialCaptureProfile) throws {
        #if compiler(>=6.0)
        guard #available(iOS 18.0, *) else {
            throw RouteACaptureError.requiresIOS18
        }

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInDualWideCamera],
            mediaType: .video,
            position: .back
        )
        guard let dualWide = discovery.devices.first else {
            throw RouteACaptureError.dualWideCameraUnavailable
        }

        guard let spatialFormat = dualWide.formats.first(where: { $0.isSpatialVideoCaptureSupported }) else {
            throw RouteACaptureError.spatialFormatUnavailable
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        let videoInput = try AVCaptureDeviceInput(device: dualWide)
        if session.canAddInput(videoInput) {
            session.addInput(videoInput)
        }

        try dualWide.lockForConfiguration()
        dualWide.activeFormat = spatialFormat
        dualWide.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(profile.frameRate))
        dualWide.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(profile.frameRate))
        dualWide.unlockForConfiguration()

        if let audioDevice = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
           session.canAddInput(audioInput) {
            session.addInput(audioInput)
        }

        if session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }

        if movieOutput.isSpatialVideoCaptureSupported {
            movieOutput.isSpatialVideoCaptureEnabled = true
        }

        if let connection = movieOutput.connection(with: .video) {
            let customSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Int(profile.targetBitrateMbps * 1_000_000.0)
                ]
            ]
            movieOutput.setOutputSettings(customSettings, for: connection)
        }
        #else
        throw RouteACaptureError.requiresIOS18
        #endif
    }

    public func startRunning() {
        if !session.isRunning {
            session.startRunning()
        }
    }

    public func stopRunning() {
        if session.isRunning {
            session.stopRunning()
        }
    }

    public func startRecording(to outputURL: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        completionHandler = completion
        movieOutput.startRecording(to: outputURL, recordingDelegate: self)
    }

    public func stopRecording() {
        if movieOutput.isRecording {
            movieOutput.stopRecording()
        }
    }
}

extension RouteASpatialCaptureEngine: AVCaptureFileOutputRecordingDelegate {
    public func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        if let error {
            completionHandler?(.failure(error))
        } else {
            completionHandler?(.success(outputFileURL))
        }
        completionHandler = nil
    }
}
