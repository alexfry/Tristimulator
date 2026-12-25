import Cocoa
import Quartz
import Metal

class PreviewViewController: NSViewController, QLPreviewingController {

    private var imageAspect: CGFloat = 16.0 / 9.0
    /// LUT / CDL / matrix previews fill the whole preview; EXR keeps its aspect-fit layout.
    private var fillsBounds = false

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if fillsBounds {
            view.subviews.first?.frame = view.bounds
            return
        }
        guard let metalView = view.subviews.first else { return }
        let parentW = view.bounds.width
        let parentH = view.bounds.height
        let scale = min(parentW / imageAspect, parentH) // height if width-limited
        let fitW = scale * imageAspect
        let fitH = scale
        metalView.frame = CGRect(
            x: (parentW - fitW) / 2,
            y: (parentH - fitH) / 2,
            width: fitW,
            height: fitH
        )
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        // .cube / .spi1d / .cdl / .cc / .ccc / .spimtx: pure Swift parsers and
        // AppKit / Metal views, no OCIO. Anything else takes the EXR path below.
        let ext = url.pathExtension.lowercased()
        let preview: QLLUTPreviewFactory.Preview?
        if CDLSniffer.cppSourceExtensions.contains(ext) {
            // public.c-plus-plus-source: an ASC .cc file, or real C++ source.
            preview = QLLUTPreviewFactory.makeCDLOrSourcePreview(for: url, frame: view.bounds)
        } else if let format = LUTFileFormat(url: url) {
            preview = QLLUTPreviewFactory.makePreview(for: url, format: format, frame: view.bounds)
        } else {
            preview = nil
        }
        if let preview {
            fillsBounds = true
            preferredContentSize = preview.preferredSize
            preview.view.frame = view.bounds
            preview.view.autoresizingMask = [.width, .height]
            view.addSubview(preview.view)
            handler(nil)
            return
        }

        guard let device     = MTLCreateSystemDefaultDevice(),
              let cmdQueue   = device.makeCommandQueue()
        else {
            handler(PreviewError.noMetalDevice)
            return
        }

        do {
            let source   = try loadEXR(url: url, device: device)
            let pipeline = try QLACESPipeline(device: device, commandQueue: cmdQueue)

            let imageW = CGFloat(source.texture.width)
            let imageH = CGFloat(source.texture.height)
            imageAspect = imageW / imageH
            preferredContentSize = NSSize(width: imageW, height: imageH)

            let metalView = QLMetalView(frame: view.bounds,
                                        device: device,
                                        commandQueue: cmdQueue,
                                        source: source,
                                        pipeline: pipeline)
            view.addSubview(metalView)
            viewDidLayout()

            handler(nil)
        } catch {
            handler(error)
        }
    }

    enum PreviewError: LocalizedError {
        case noMetalDevice
        var errorDescription: String? { "No Metal device available for Quick Look preview" }
    }
}
