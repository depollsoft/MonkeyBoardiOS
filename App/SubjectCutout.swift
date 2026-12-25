import CoreImage
import Vision

enum SubjectCutout {
    /// Cuts the main subjects out of a picture on the device, or returns nil if there are none.
    static func make(from image: CGImage) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: image)
            guard (try? handler.perform([request])) != nil,
                  let subjects = request.results?.first, !subjects.allInstances.isEmpty,
                  let buffer = try? subjects.generateMaskedImage(ofInstances: subjects.allInstances, from: handler,
                                                                 croppedToInstancesExtent: true) else { return nil }
            let masked = CIImage(cvPixelBuffer: buffer)
            return CIContext().createCGImage(masked, from: masked.extent)
        }.value
    }
}
