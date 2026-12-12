import CoreImage
import CoreVideo
import Testing
@testable import Pilot

/// The camera's background (spec `loom-recording.html`, T16), on made-up frames: no camera and no Vision.
@Suite struct CameraEffectsTests {
    private static func grey(_ value: UInt8, _ format: OSType) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, format, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        memset(try #require(CVPixelBufferGetBaseAddress(buffer)), Int32(value), CVPixelBufferGetBytesPerRow(buffer) * 64)
        return buffer
    }

    /// Dev build 3735: in a dim room Vision was half sure of Sven's dark shirt, and the mask's grey was read as a gamma
    /// colour, so half sure was drawn at a fifth and his body went see-through.
    @Test func halfSureIsNotPaintedOver() throws {
        let mask = try Self.grey(128, kCVPixelFormatType_OneComponent8)
        let drawn = try #require(CameraCompositor(CameraLook(background: .night)) { _ in mask }.compose(try Self.grey(255, kCVPixelFormatType_32BGRA)))
        var light = [Float](repeating: 0, count: 4)
        CIContext().render(CIImage(cvPixelBuffer: drawn), toBitmap: &light, rowBytes: 16, bounds: CGRect(x: 32, y: 60, width: 1, height: 1),
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB))
        #expect(light[0] >= 0.5, "a white person over a dark night: \(light[0]) of them is left")
    }
}
