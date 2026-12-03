import CoreMedia
import CoreVideo
import ScreenCaptureKit
import VideoToolbox

/// Turns stream buffers into images on a dedicated background queue.
final class ScrollFrameReceiver: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label: "com.zhangshuohua.peg.scroll-frames", qos: .userInteractive)
    private let onImage: (CGImage, Double) -> Void

    init(onImage: @escaping (CGImage, Double) -> Void) {
        self.onImage = onImage
        super.init()
    }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }

        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw),
              status == .complete
        else { return }

        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        guard let image else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let seconds = time.isValid ? CMTimeGetSeconds(time) : 0
        onImage(image, seconds)
    }
}
