//
//  IOSMetalEDRView.swift
//  TristimulatoriOS
//

import Metal
import MetalKit
import MetalPerformanceShaders
import simd
import SwiftUI
import UIKit

struct IOSMetalEDRView: UIViewRepresentable {
    let engine: IOSImageEngine
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(engine: engine, onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView(frame: .zero, device: engine.device ?? MTLCreateSystemDefaultDevice())
        mtkView.delegate = context.coordinator
        mtkView.colorPixelFormat = .rgba16Float
        mtkView.framebufferOnly = false
        mtkView.enableSetNeedsDisplay = true
        mtkView.isPaused = true
        mtkView.backgroundColor = .black
        mtkView.isOpaque = true

        if let metalLayer = mtkView.layer as? CAMetalLayer {
            metalLayer.pixelFormat = .rgba16Float
            metalLayer.wantsExtendedDynamicRangeContent = true
            metalLayer.colorspace = iosColorSpace(for: engine.metalSurfaceIdentifier)
        }

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)

        pinch.delegate = context.coordinator
        pan.delegate = context.coordinator

        mtkView.addGestureRecognizer(pinch)
        mtkView.addGestureRecognizer(pan)
        mtkView.addGestureRecognizer(doubleTap)
        mtkView.addGestureRecognizer(singleTap)

        context.coordinator.mtkView = mtkView
        return mtkView
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.engine = engine
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.exposureScrubbing = engine.isExposureScrubbing

        if let metalLayer = uiView.layer as? CAMetalLayer {
            metalLayer.wantsExtendedDynamicRangeContent = true
            let desired = iosColorSpace(for: engine.metalSurfaceIdentifier)
            if metalLayer.colorspace != desired {
                metalLayer.colorspace = desired
            }
        }
        if let screen = uiView.window?.windowScene?.screen {
            engine.updateEDRHeadroom(screen: screen)
        }
        if context.coordinator.lastRevision != engine.renderRevision {
            context.coordinator.lastRevision = engine.renderRevision
            uiView.setNeedsDisplay()
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
        var engine: IOSImageEngine
        var onSingleTap: () -> Void
        weak var mtkView: MTKView?
        var lastRevision: UInt64 = 0

        private var commandQueue: MTLCommandQueue?
        private var pipelineState: MTLRenderPipelineState?
        private var samplerState: MTLSamplerState?
        private var transformedTexture: MTLTexture?
        private var previewScaler: MPSImageBilinearScale?
        private var previewWork: MTLTexture?
        private var previewOutput: MTLTexture?
        /// Signature of the inputs baked into `transformedTexture`.
        private var processedKey: ProcessedKey?

        struct ProcessedKey: Equatable {
            let source: ObjectIdentifier
            let pipelineRevision: UInt64
            let exposure: Float
            let channel: IOSViewChannel
            let width: Int
            let height: Int
            let preview: Bool
        }

        /// True while the user drags the exposure slider (preview at screen resolution).
        var exposureScrubbing = false

        // Interactive zoom/pan state (1.0 = aspect-fit)
        private var zoomScale: CGFloat = 1.0
        private var panOffset: CGPoint = .zero
        private var pinchStartScale: CGFloat = 1.0
        private var panStartOffset: CGPoint = .zero

        struct Vertex {
            var position: SIMD2<Float>
            var texCoord: SIMD2<Float>
        }

        struct Uniforms {
            var maxEDRHeadroom: Float
            var padding: SIMD3<Float>
        }

        init(engine: IOSImageEngine, onSingleTap: @escaping () -> Void) {
            self.engine = engine
            self.onSingleTap = onSingleTap
            super.init()
            if let device = engine.device {
                commandQueue = device.makeCommandQueue()
                setupRenderPipeline(device: device)
            }
        }

        private func setupRenderPipeline(device: MTLDevice) {
            guard let library = device.makeDefaultLibrary(),
                  let vfn = library.makeFunction(name: "vertexShader"),
                  let ffn = library.makeFunction(name: "fragmentShader") else {
                return
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vfn
            desc.fragmentFunction = ffn
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            desc.colorAttachments[0].isBlendingEnabled = false
            pipelineState = try? device.makeRenderPipelineState(descriptor: desc)

            let samp = MTLSamplerDescriptor()
            samp.minFilter = .linear
            samp.magFilter = .linear
            samp.mipFilter = .notMipmapped
            samp.sAddressMode = .clampToEdge
            samp.tAddressMode = .clampToEdge
            samplerState = device.makeSamplerState(descriptor: samp)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
                || (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
        }

        @objc func handleSingleTap(_ gr: UITapGestureRecognizer) {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            if abs(zoomScale - 1.0) > 0.05 || hypot(panOffset.x, panOffset.y) > 4 {
                zoomScale = 1.0
                panOffset = .zero
            } else {
                // Actual Size: one image pixel per screen pixel (desktop "Actual Size")
                if let view = mtkView, let tex = engine.sourceTexture, tex.width > 0 {
                    let scale = view.window?.screen.scale ?? view.contentScaleFactor
                    let viewPxW = view.bounds.width * scale
                    let viewPxH = view.bounds.height * scale
                    let swap = (5...8).contains(engine.imageOrientation)
                    let texW = CGFloat(swap ? tex.height : tex.width)
                    let texH = CGFloat(swap ? tex.width : tex.height)
                    let fit = min(viewPxW / texW, viewPxH / texH)
                    zoomScale = fit > 0 ? max(1.0, 1.0 / fit) : 1.0
                    if zoomScale < 1.05 { zoomScale = 1.0 }
                } else {
                    zoomScale = 1.0
                }
                panOffset = .zero
            }
            mtkView?.setNeedsDisplay()
        }

        @objc func handlePinch(_ gr: UIPinchGestureRecognizer) {
            switch gr.state {
            case .began:
                pinchStartScale = zoomScale
            case .changed:
                let next = max(0.5, min(20.0, pinchStartScale * gr.scale))
                zoomScale = next
                mtkView?.setNeedsDisplay()
            case .ended, .cancelled:
                if zoomScale < 1.0 {
                    zoomScale = 1.0
                    panOffset = .zero
                    mtkView?.setNeedsDisplay()
                }
            default:
                break
            }
        }

        @objc func handlePan(_ gr: UIPanGestureRecognizer) {
            guard zoomScale > 1.01 else { return }
            switch gr.state {
            case .began:
                panStartOffset = panOffset
            case .changed:
                let t = gr.translation(in: mtkView)
                panOffset = CGPoint(x: panStartOffset.x + t.x, y: panStartOffset.y + t.y)
                mtkView?.setNeedsDisplay()
            default:
                break
            }
        }


        /// Screen-resolution preview for exposure scrubbing that keeps the
        /// source aspect ratio. (The desktop ViewportOCIOHelper sizes width and
        /// height independently against the drawable, which stretches portrait
        /// sources on a portrait phone and changes the texture's aspect, so the
        /// EXIF orientation swap then produced a landscape image.)
        private func prepareAspectPreservingPreview(
            source: MTLTexture,
            drawableSize: CGSize,
            device: MTLDevice,
            commandBuffer: MTLCommandBuffer
        ) -> (input: MTLTexture, output: MTLTexture)? {
            let longestDrawable = Double(max(drawableSize.width, drawableSize.height)) * 1.1
            let longestSource = Double(max(source.width, source.height))
            guard longestSource > 0 else { return nil }
            let scale = min(1.0, longestDrawable / longestSource)
            // Skip if the saving is small (< 20% fewer pixels).
            if scale * scale > 0.8 { return nil }
            let w = max(1, Int((Double(source.width) * scale).rounded()))
            let h = max(1, Int((Double(source.height) * scale).rounded()))

            func ensure(_ tex: inout MTLTexture?, format: MTLPixelFormat) {
                if let t = tex, t.width == w, t.height == h, t.pixelFormat == format { return }
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite]
                d.storageMode = .private
                tex = device.makeTexture(descriptor: d)
            }
            ensure(&previewWork, format: source.pixelFormat)
            ensure(&previewOutput, format: .rgba16Float)
            guard let work = previewWork, let out = previewOutput else { return nil }
            if previewScaler == nil { previewScaler = MPSImageBilinearScale(device: device) }
            previewScaler?.encode(commandBuffer: commandBuffer, sourceTexture: source, destinationTexture: work)
            return (work, out)
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            view.setNeedsDisplay()
        }

        func draw(in view: MTKView) {
            guard let commandQueue,
                  let pipelineState,
                  let samplerState,
                  let drawable = view.currentDrawable,
                  let rpd = view.currentRenderPassDescriptor else {
                return
            }

            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.04, green: 0.04, blue: 0.04, alpha: 1.0)

            guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }

            guard let sourceTex = engine.sourceTexture else {
                if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) {
                    enc.endEncoding()
                }
                commandBuffer.present(drawable)
                commandBuffer.commit()
                return
            }

            // OCIO compute runs only when the source, pipeline, exposure or
            // channel changed. Pan / zoom / chrome redraws reuse the cached
            // processed texture (like the desktop's processed-still cache).
            var displayTexture = sourceTex
            if let gpu = engine.gpuProcessor, engine.isPipelineReady, let device = view.device {
                let drawable = view.drawableSize
                // While scrubbing exposure, process at (about) screen resolution —
                // the desktop ViewportOCIOHelper strategy — then refine at full
                // resolution when the drag ends.
                let preview = exposureScrubbing
                let key = ProcessedKey(
                    source: ObjectIdentifier(sourceTex),
                    pipelineRevision: engine.pipelineRevision,
                    exposure: engine.exposure,
                    channel: engine.channel,
                    width: Int(drawable.width),
                    height: Int(drawable.height),
                    preview: preview
                )
                // A cached full-res result stays valid across drawable size changes.
                let cachedOK: Bool = {
                    guard let c = processedKey, transformedTexture != nil else { return false }
                    if c.preview { return c == key }
                    if preview { return false }
                    return c.source == key.source && c.pipelineRevision == key.pipelineRevision
                        && c.exposure == key.exposure && c.channel == key.channel
                }()

                if cachedOK, let outTex = transformedTexture {
                    displayTexture = outTex
                } else {
                    var input = sourceTex
                    var output: MTLTexture?
                    if preview {
                        let result = prepareAspectPreservingPreview(
                            source: sourceTex,
                            drawableSize: drawable,
                            device: device,
                            commandBuffer: commandBuffer)
                        if let result {
                            input = result.input
                            output = result.output
                        }
                    }
                    if output == nil {
                        if transformedTexture == nil
                            || transformedTexture?.width != sourceTex.width
                            || transformedTexture?.height != sourceTex.height
                            || (processedKey?.preview ?? false) {
                            let td = MTLTextureDescriptor.texture2DDescriptor(
                                pixelFormat: .rgba16Float,
                                width: sourceTex.width,
                                height: sourceTex.height,
                                mipmapped: false
                            )
                            td.usage = [.shaderRead, .shaderWrite]
                            td.storageMode = .private
                            transformedTexture = device.makeTexture(descriptor: td)
                        }
                        output = transformedTexture
                    } else {
                        transformedTexture = output
                    }
                    if let outTex = output,
                       gpu.encodeTransform(
                        into: commandBuffer,
                        input: input,
                        output: outTex,
                        exposure: engine.exposure,
                        channelMask: engine.channel.mask
                       ) {
                        displayTexture = outTex
                        processedKey = ProcessedKey(
                            source: key.source, pipelineRevision: key.pipelineRevision,
                            exposure: key.exposure, channel: key.channel,
                            width: key.width, height: key.height,
                            preview: preview && ObjectIdentifier(input) != ObjectIdentifier(sourceTex))
                    }
                }
            }

            // Aspect-fit + zoom/pan quad in NDC
            let viewW = max(Float(view.bounds.width), 1)
            let viewH = max(Float(view.bounds.height), 1)
            let orientation = engine.imageOrientation
            let swapAxes = (5...8).contains(orientation)
            let dispW = Float(swapAxes ? displayTexture.height : displayTexture.width)
            let dispH = Float(swapAxes ? displayTexture.width : displayTexture.height)
            let imgAspect = dispW / max(dispH, 1)
            let viewAspect = viewW / viewH

            var scaleX: Float = 1.0
            var scaleY: Float = 1.0
            if imgAspect > viewAspect {
                scaleY = viewAspect / imgAspect
            } else {
                scaleX = imgAspect / viewAspect
            }

            let z = Float(zoomScale)
            scaleX *= z
            scaleY *= z

            let tx = Float(panOffset.x) * 2.0 / viewW
            let ty = -Float(panOffset.y) * 2.0 / viewH

            // Map display-space UVs through the EXIF orientation (1...8).
            func src(_ u: Float, _ v: Float) -> SIMD2<Float> {
                switch orientation {
                case 2: return SIMD2(1 - u, v)          // mirror horizontal
                case 3: return SIMD2(1 - u, 1 - v)      // rotate 180
                case 4: return SIMD2(u, 1 - v)          // mirror vertical
                case 5: return SIMD2(v, u)              // transpose
                case 6: return SIMD2(v, 1 - u)          // rotate 90 CW
                case 7: return SIMD2(1 - v, 1 - u)      // transverse
                case 8: return SIMD2(1 - v, u)          // rotate 90 CCW
                default: return SIMD2(u, v)
                }
            }
            var vertices: [Vertex] = [
                Vertex(position: SIMD2(-scaleX + tx, -scaleY + ty), texCoord: src(0, 1)),
                Vertex(position: SIMD2(-scaleX + tx,  scaleY + ty), texCoord: src(0, 0)),
                Vertex(position: SIMD2( scaleX + tx, -scaleY + ty), texCoord: src(1, 1)),
                Vertex(position: SIMD2( scaleX + tx,  scaleY + ty), texCoord: src(1, 0))
            ]

            let headroom = Float(view.window?.windowScene?.screen.potentialEDRHeadroom ?? engine.potentialEDRHeadroom)
            var uniforms = Uniforms(maxEDRHeadroom: max(headroom, 1.0), padding: SIMD3<Float>(0, 0, 0))

            if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) {
                enc.setRenderPipelineState(pipelineState)
                enc.setVertexBytes(&vertices, length: MemoryLayout<Vertex>.stride * vertices.count, index: 0)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 0)
                enc.setFragmentTexture(displayTexture, index: 0)
                enc.setFragmentSamplerState(samplerState, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                enc.endEncoding()
            }

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}

func iosColorSpace(for identifier: String) -> CGColorSpace? {
    let name: CFString?
    switch identifier {
    case "displayP3": name = CGColorSpace.displayP3
    case "extendedDisplayP3": name = CGColorSpace.extendedDisplayP3
    case "linearDisplayP3": name = CGColorSpace.linearDisplayP3
    case "extendedLinearDisplayP3": name = CGColorSpace.extendedLinearDisplayP3
    case "sRGB": name = CGColorSpace.sRGB
    case "extendedSRGB": name = CGColorSpace.extendedSRGB
    case "linearSRGB": name = CGColorSpace.linearSRGB
    case "extendedLinearSRGB": name = CGColorSpace.extendedLinearSRGB
    case "genericRGBLinear": name = CGColorSpace.genericRGBLinear
    case "adobeRGB1998": name = CGColorSpace.adobeRGB1998
    case "dcip3": name = CGColorSpace.dcip3
    case "itur_709": name = CGColorSpace.itur_709
    case "itur_2020": name = CGColorSpace.itur_2020
    case "itur_2100_HLG": name = CGColorSpace.itur_2100_HLG
    case "itur_2100_PQ": name = CGColorSpace.itur_2100_PQ
    case "rommrgb": name = CGColorSpace.rommrgb
    case "extendedGray": name = CGColorSpace.extendedGray
    case "linearGray": name = CGColorSpace.linearGray
    case "extendedLinearGray": name = CGColorSpace.extendedLinearGray
    default: name = nil
    }
    if let name, let cs = CGColorSpace(name: name) { return cs }
    return CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
}
