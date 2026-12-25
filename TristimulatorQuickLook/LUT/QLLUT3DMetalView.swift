//
//  QLLUT3DMetalView.swift
//  TristimulatorQuickLook
//
//  3D LUT preview at full resolution: every cube sample is an opaque Metal
//  point and every neighbouring pair a faint mesh line (one shared vertex
//  buffer, indexed .line primitives), with a
//  faint reference box for the identity (the input domain), an
//  orbit camera matching the 3D scopes (drag orbit, option/right-drag pan,
//  scroll / pinch zoom, double-click reset) and a metadata overlay.
//
//  World axes: R → x, G → y (up), B → z. Vertex colours are the sample's
//  output RGB clamped to [0, 1] and shown as display-encoded sRGB.
//

import AppKit
import Metal
import MetalKit
import QuartzCore
import simd

// MARK: - GPU types (match LUT3DShaders.metal)

struct QLLUT3DLine {
    var a: SIMD4<Float>
    var b: SIMD4<Float>
    var colorA: SIMD4<Float>
    var colorB: SIMD4<Float>
    var params: SIMD4<Float>     // x = width in points
}

struct QLLUT3DViewUniforms {
    var viewportSize: SIMD2<Float>
    var pointScale: Float
    var pointSize: Float = 0     // vertex point diameter in points
    var boxColor: SIMD4<Float> = .zero   // reference box colour (depends on light / dark appearance)
    var meshAlpha: Float = 0     // connecting-mesh opacity (density adaptive)
}

struct QLLUT3DPoint {
    var position: SIMD4<Float>
    var color: SIMD4<Float>
}

// MARK: - Geometry

enum QLLUT3DGeometry {
    /// Vertex point diameter in points (scaled by the backing factor in the shader).
    /// Points are the primary read of the cube, so they stay clearly larger than the 1 px mesh.
    static func pointSize(forSize n: Int) -> Float {
        if n >= 65 { return 2.5 }
        if n >= 33 { return 3.25 }
        if n >= 18 { return 3.75 }
        return 4.5
    }

    /// Connecting-mesh opacity. Dense cubes stack hundreds of thousands of overlapping
    /// lines, so they get a much fainter mesh to keep the points dominant.
    static func meshAlpha(forSize n: Int) -> Float {
        if n >= 65 { return 0.06 }
        if n >= 33 { return 0.10 }
        return 0.15
    }

    struct Built {
        /// One vertex per cube sample (n³), shared by the point pass and the indexed mesh.
        var vertexBuffer: MTLBuffer
        var vertexCount: Int
        /// UInt32 index pairs for .line: every neighbour along R, G and B (up to 3·n²·(n−1) segments).
        var indexBuffer: MTLBuffer?
        var indexCount: Int
        var reference: [QLLUT3DLine]
        /// Maps LUT output space into a ~unit box centred on the origin.
        var modelMatrix: simd_float4x4
        var pointSize: Float
        var meshAlpha: Float
        var byteCount: Int { vertexBuffer.length + (indexBuffer?.length ?? 0) }
    }

    /// Full resolution: every sample is a point and every neighbouring pair is a mesh segment.
    static func build(_ cube: LUT3DTable, device: MTLDevice) -> Built? {
        let n = cube.size
        let count = cube.values.count
        guard n > 0, count == n * n * n,
              let vertexBuffer = device.makeBuffer(length: count * MemoryLayout<QLLUT3DPoint>.stride,
                                                   options: .storageModeShared)
        else { return nil }
        let zero = SIMD3<Float>(repeating: 0), one = SIMD3<Float>(repeating: 1)

        // Written straight into the Metal buffers, so a 65³ cube needs no second CPU copy.
        let verts = vertexBuffer.contents().bindMemory(to: QLLUT3DPoint.self, capacity: count)
        for i in 0..<count {
            let v = cube.values[i]
            let ok = v.x.isFinite && v.y.isFinite && v.z.isFinite
            // w = 0 marks a non-finite sample; the point shader culls it and no segment uses it.
            verts[i] = QLLUT3DPoint(position: ok ? SIMD4(v, 1) : SIMD4(0, 0, 0, 0),
                                    color: ok ? SIMD4(v.clamped(lowerBound: zero, upperBound: one), 1) : SIMD4(0, 0, 0, 0))
        }

        let maxIndices = n > 1 ? 3 * n * n * (n - 1) * 2 : 0
        var indexBuffer: MTLBuffer?
        var indexCount = 0
        if maxIndices > 0,
           let buffer = device.makeBuffer(length: maxIndices * MemoryLayout<UInt32>.stride, options: .storageModeShared) {
            let idx = buffer.contents().bindMemory(to: UInt32.self, capacity: maxIndices)
            func segment(_ a: Int, _ b: Int) {
                guard verts[a].position.w != 0, verts[b].position.w != 0 else { return }
                idx[indexCount] = UInt32(a)
                idx[indexCount + 1] = UInt32(b)
                indexCount += 2
            }
            for b in 0..<n {
                for g in 0..<n {
                    for r in 0..<n {
                        let i = r + n * (g + n * b)          // .cube order: red fastest
                        if r + 1 < n { segment(i, i + 1) }          // along R
                        if g + 1 < n { segment(i, i + n) }          // along G
                        if b + 1 < n { segment(i, i + n * n) }      // along B
                    }
                }
            }
            indexBuffer = buffer
        }

        // Reference: the input domain box, i.e. where an identity LUT's lattice would sit.
        let lo = cube.domainMin, hi = cube.domainMax
        func corner(_ bits: Int) -> SIMD3<Float> {
            SIMD3(bits & 1 != 0 ? hi.x : lo.x, bits & 2 != 0 ? hi.y : lo.y, bits & 4 != 0 ? hi.z : lo.z)
        }
        var reference: [QLLUT3DLine] = []
        let refColor = SIMD4<Float>(1, 1, 1, 0.22)
        for a in 0..<8 {
            for bit in [1, 2, 4] where a & bit == 0 {
                reference.append(QLLUT3DLine(a: SIMD4(corner(a), 1), b: SIMD4(corner(a | bit), 1),
                                             colorA: refColor, colorB: refColor, params: SIMD4(1, 1, 0, 0)))  // y = 1: use boxColor
            }
        }
        // Axis stubs from the domain minimum, past the box, in R / G / B.
        let span = hi - lo
        let axisColors: [SIMD4<Float>] = [SIMD4(1, 0.36, 0.34, 0.9), SIMD4(0.38, 0.88, 0.42, 0.9), SIMD4(0.38, 0.58, 1, 0.9)]
        for c in 0..<3 {
            var start = lo
            start[c] = hi[c]
            var end = start
            end[c] += span[c] * 0.12
            reference.append(QLLUT3DLine(a: SIMD4(start, 1), b: SIMD4(end, 1),
                                         colorA: axisColors[c], colorB: axisColors[c], params: SIMD4(2, 0, 0, 0)))
        }

        // Fit outputs and the domain box into the view.
        let out = cube.outputBounds
        let bmin = simd_min(out.min, lo)
        let bmax = simd_max(out.max, hi)
        let center = (bmin + bmax) * 0.5
        let extent = max((bmax - bmin).max(), 1e-6)
        let s = 1.0 / extent
        var model = matrix_identity_float4x4
        model.columns.0.x = s
        model.columns.1.y = s
        model.columns.2.z = s
        model.columns.3 = SIMD4(-center * s, 1)

        return Built(vertexBuffer: vertexBuffer, vertexCount: count,
                     indexBuffer: indexBuffer, indexCount: indexCount,
                     reference: reference, modelMatrix: model,
                     pointSize: pointSize(forSize: n),
                     meshAlpha: meshAlpha(forSize: n))
    }
}

// MARK: - Shared camera

/// One camera for every 3D LUT preview, so rotation, pan and zoom carry over
/// when arrowing between files. Reads and writes go to an in-memory copy; it is
/// saved to UserDefaults (the extension's own container) at the end of a drag,
/// on reset, and 0.25 s after the last scroll / pinch zoom, so the camera also
/// survives Quick Look recycling the extension process.
@MainActor
enum QLLUT3DCameraStore {
    private static var cached: LUT3DCameraState?
    private static var pendingSave: DispatchWorkItem?

    static var current: LUT3DCameraState {
        get {
            if let cached { return cached }
            let loaded = LUT3DCameraState.load(from: .standard)
            cached = loaded
            return loaded
        }
        set { cached = newValue }
    }

    static func persistNow() {
        pendingSave?.cancel()
        pendingSave = nil
        current.save(to: .standard)
    }

    static func persistSoon(after delay: TimeInterval = 0.25) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { persistNow() } }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

// MARK: - Metal view

final class QLLUT3DMetalView: MTKView, MTKViewDelegate {
    static let fovY: Float = 35 * .pi / 180
    static let distanceRange = LUT3DCameraState.distanceRange
    static let pitchLimit = LUT3DCameraState.pitchLimit
    static let maxPan = LUT3DCameraState.maxPan

    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState          // thick reference lines
    private let pointPipeline: MTLRenderPipelineState
    private let meshPipeline: MTLRenderPipelineState
    private let pointDepth: MTLDepthStencilState
    private let meshDepth: MTLDepthStencilState
    private let referenceDepth: MTLDepthStencilState
    private let vertexBuffer: MTLBuffer
    private let vertexCount: Int
    private let indexBuffer: MTLBuffer?
    private let indexCount: Int
    private let referenceBuffer: MTLBuffer?
    private let referenceCount: Int
    private let modelMatrix: simd_float4x4
    private let pointSizePoints: Float
    private let meshAlpha: Float

    /// Shared across previews (see QLLUT3DCameraStore); read at init so the first frame uses it.
    private var camera = QLLUT3DCameraStore.current {
        didSet {
            QLLUT3DCameraStore.current = camera
            onCameraChange?(camera)
        }
    }
    /// Called on every camera change (orbit, pan, zoom, reset); the preview uses it to show or hide Reset.
    var onCameraChange: ((LUT3DCameraState) -> Void)?
    var cameraState: LUT3DCameraState { camera }
    private var yaw: Float {
        get { camera.yaw }
        set { camera.yaw = newValue }
    }
    private var pitch: Float {
        get { camera.pitch }
        set { camera.pitch = newValue }
    }
    private var distance: Float {
        get { camera.distance }
        set { camera.distance = newValue }
    }
    private var target: SIMD3<Float> {
        get { camera.target }
        set { camera.target = newValue }
    }
    private var lastDragPoint: NSPoint?

    init?(frame: CGRect, device: MTLDevice, geometry: QLLUT3DGeometry.Built) {
        guard let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: Bundle(for: QLLUT3DMetalView.self)),
              let vfn = library.makeFunction(name: "lut3DLineVertex"),
              let ffn = library.makeFunction(name: "lut3DLineFragment")
        else { return nil }

        let samples = device.supportsTextureSampleCount(4) ? 4 : 1
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.rasterSampleCount = samples
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        desc.depthAttachmentPixelFormat = .depth32Float
        guard let pso = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }

        guard let pvfn = library.makeFunction(name: "lut3DPointVertex"),
              let pffn = library.makeFunction(name: "lut3DPointFragment")
        else { return nil }
        desc.vertexFunction = pvfn
        desc.fragmentFunction = pffn
        // Opaque points: blending off (with no discard and depth write on) keeps
        // hardware hidden-surface removal and early-Z for the n³ point pass.
        desc.colorAttachments[0].isBlendingEnabled = false
        guard let pointPSO = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        desc.colorAttachments[0].isBlendingEnabled = true

        guard let mvfn = library.makeFunction(name: "lut3DMeshVertex"),
              let mffn = library.makeFunction(name: "lut3DMeshFragment")
        else { return nil }
        desc.vertexFunction = mvfn
        desc.fragmentFunction = mffn
        guard let meshPSO = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }

        func depth(_ compare: MTLCompareFunction, write: Bool) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)
        }
        // Draw order is points, then mesh, then reference box. Opaque points write depth
        // first; the translucent mesh tests with .less (no write), so lines behind a point
        // are rejected early and line ends never overdraw the point at the same depth.
        guard let pointDS = depth(.less, write: true),
              let meshDS = depth(.less, write: false),
              let referenceDS = depth(.lessEqual, write: false)
        else { return nil }

        commandQueue = queue
        pipeline = pso
        pointPipeline = pointPSO
        meshPipeline = meshPSO
        pointDepth = pointDS
        meshDepth = meshDS
        referenceDepth = referenceDS
        vertexBuffer = geometry.vertexBuffer
        vertexCount = geometry.vertexCount
        indexBuffer = geometry.indexBuffer
        indexCount = geometry.indexCount
        referenceCount = geometry.reference.count
        referenceBuffer = referenceCount > 0
            ? device.makeBuffer(bytes: geometry.reference, length: MemoryLayout<QLLUT3DLine>.stride * referenceCount,
                                options: .storageModeShared)
            : nil
        modelMatrix = geometry.modelMatrix
        pointSizePoints = geometry.pointSize
        meshAlpha = geometry.meshAlpha

        super.init(frame: frame, device: device)

        colorPixelFormat = .bgra8Unorm
        depthStencilPixelFormat = .depth32Float
        sampleCount = samples
        // Transparent canvas: clear to zero alpha and let the layer composite the
        // premultiplied output over Finder / Quick Look's own background.
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        if let layer = self.layer as? CAMetalLayer {
            layer.isOpaque = false
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        }
        delegate = self
        isPaused = true
        enableSetNeedsDisplay = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Interaction (matches Scope3DMTKView)

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func resetCamera() {
        camera = .default
        QLLUT3DCameraStore.persistNow()
        needsDisplay = true
    }

    /// R resets the camera (Quick Look takes double-click to open the file). Every other key,
    /// including Space and the arrows, goes up the responder chain to Quick Look.
    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if mods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "r" {
            resetCamera()
            return
        }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            resetCamera()
            return
        }
        beginDrag(event)
    }

    override func mouseDragged(with event: NSEvent) {
        drag(event, pan: event.modifierFlags.contains(.option))
    }

    override func mouseUp(with event: NSEvent) { endDrag() }
    override func rightMouseDown(with event: NSEvent) { beginDrag(event) }
    override func rightMouseDragged(with event: NSEvent) { drag(event, pan: true) }
    override func rightMouseUp(with event: NSEvent) { endDrag() }

    private func beginDrag(_ event: NSEvent) {
        lastDragPoint = convert(event.locationInWindow, from: nil)
        enableSetNeedsDisplay = false
        isPaused = false
    }

    private func drag(_ event: NSEvent, pan: Bool) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let last = lastDragPoint else { lastDragPoint = pt; return }
        let dx = Float(pt.x - last.x), dy = Float(pt.y - last.y)
        lastDragPoint = pt
        if pan {
            self.pan(dx: dx, dy: dy)
        } else {
            yaw -= dx * 0.01
            yaw = atan2(sin(yaw), cos(yaw))
            pitch = min(max(pitch - dy * 0.01, -Self.pitchLimit), Self.pitchLimit)
        }
    }

    private func endDrag() {
        if lastDragPoint != nil { QLLUT3DCameraStore.persistNow() }
        lastDragPoint = nil
        isPaused = true
        enableSetNeedsDisplay = true
        needsDisplay = true
    }

    private func pan(dx: Float, dy: Float) {
        let fitSize = Float(max(min(bounds.width, bounds.height), 1))
        let worldPerPoint = 2 * distance * tan(Self.fovY / 2) / fitSize
        let basis = cameraBasis()
        var t = target - (basis.right * dx + basis.up * dy) * worldPerPoint
        let len = simd_length(t)
        if len > Self.maxPan { t *= Self.maxPan / len }
        target = t
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = Float(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        zoom(by: exp(-delta))
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 / max(Float(1 + event.magnification), 0.1))
    }

    private func zoom(by factor: Float) {
        distance = min(max(distance * factor, Self.distanceRange.lowerBound), Self.distanceRange.upperBound)
        QLLUT3DCameraStore.persistSoon()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    // MARK: Camera

    private var eyeOffset: SIMD3<Float> {
        SIMD3(distance * cos(pitch) * sin(yaw), distance * sin(pitch), distance * cos(pitch) * cos(yaw))
    }

    private func cameraBasis() -> (right: SIMD3<Float>, up: SIMD3<Float>) {
        let f = simd_normalize(-eyeOffset)
        let r = simd_normalize(simd_cross(f, SIMD3<Float>(0, 1, 0)))
        return (r, simd_cross(r, f))
    }

    private func viewProjection(aspect: Float) -> simd_float4x4 {
        QLLUT3DMath.perspectiveFit(fov: Self.fovY, aspect: aspect, near: 0.05, far: 50)
            * QLLUT3DMath.lookAt(eye: target + eyeOffset, target: target, up: SIMD3(0, 1, 0))
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsDisplay = true
    }

    func draw(in view: MTKView) {
        guard let drawable = currentDrawable,
              let pass = currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer()
        else { return }

        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let size = drawableSize
        let aspect = Float(size.width / max(size.height, 1))
        var mvp = viewProjection(aspect: aspect) * modelMatrix
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let boxColor: SIMD4<Float> = dark ? SIMD4(1, 1, 1, 0.22) : SIMD4(0, 0, 0, 0.28)
        var uniforms = QLLUT3DViewUniforms(viewportSize: SIMD2(Float(size.width), Float(size.height)),
                                           pointScale: Float(window?.backingScaleFactor ?? 2),
                                           pointSize: pointSizePoints,
                                           boxColor: boxColor,
                                           meshAlpha: meshAlpha)

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.size, index: 1)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<QLLUT3DViewUniforms>.stride, index: 2)

        // 1. Every cube sample as an opaque square point (depth tested and written)
        if vertexCount > 0 {
            encoder.setRenderPipelineState(pointPipeline)
            encoder.setDepthStencilState(pointDepth)
            encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: vertexCount)
        }
        // 2. Faint full-resolution mesh from the shared vertices (depth tested, not written)
        if let indexBuffer, indexCount > 0 {
            encoder.setRenderPipelineState(meshPipeline)
            encoder.setDepthStencilState(meshDepth)
            encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
            encoder.drawIndexedPrimitives(type: .line, indexCount: indexCount, indexType: .uint32,
                                          indexBuffer: indexBuffer, indexBufferOffset: 0)
        }
        // 3. Reference box and axes (translucent, depth tested, not written)
        if let referenceBuffer, referenceCount > 0 {
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(referenceDepth)
            encoder.setVertexBuffer(referenceBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: referenceCount)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

// MARK: - Math (same conventions as Scope3DMath in the app)

enum QLLUT3DMath {
    static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let f = simd_normalize(target - eye)
        let s = simd_normalize(simd_cross(f, up))
        let u = simd_cross(s, f)
        return simd_float4x4(columns: (
            SIMD4<Float>(s.x, u.x, -f.x, 0),
            SIMD4<Float>(s.y, u.y, -f.y, 0),
            SIMD4<Float>(s.z, u.z, -f.z, 0),
            SIMD4<Float>(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)
        ))
    }

    /// Perspective whose field of view applies to the smaller of width and height.
    static func perspectiveFit(fov: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let a = max(aspect, 1e-3)
        guard a < 1 else { return perspective(fovY: fov, aspect: a, near: near, far: far) }
        let fovY = 2 * atan(tan(fov * 0.5) / a)
        return perspective(fovY: fovY, aspect: a, near: near, far: far)
    }

    /// Right-handed perspective projection with Metal's [0, 1] clip depth.
    static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let ys = 1 / tan(fovY * 0.5)
        let xs = ys / max(aspect, 1e-3)
        let zs = far / (near - far)
        return simd_float4x4(columns: (
            SIMD4<Float>(xs, 0, 0, 0),
            SIMD4<Float>(0, ys, 0, 0),
            SIMD4<Float>(0, 0, zs, -1),
            SIMD4<Float>(0, 0, zs * near, 0)
        ))
    }
}

// MARK: - Overlay

/// Metadata panel, interaction hint and optional shaper inset drawn over the
/// Metal view. Ignores mouse events so orbiting works everywhere.
final class QLLUT3DOverlayView: NSView {
    private let title: String
    private let subtitle: String?
    private let lines: [String]
    private let shaper: LUT1DTable?
    private let shaperPlot: QLCurvePlot?

    init(frame: NSRect, title: String, subtitle: String?, lines: [String], shaper: LUT1DTable?) {
        self.title = title
        self.subtitle = subtitle
        self.lines = lines
        self.shaper = shaper
        self.shaperPlot = shaper.map { QLLUTCurves.plot(for: $0, showAxisLabels: false, maxPoints: 512, width: 1.3) }
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true    // compact / full layout depends on size
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Finder's preview pane: the lattice alone; the info is for Space-bar Quick Look.
        if QLLUTStyle.isCompact(bounds.size) { return }

        // Info panel, top-left.
        let titleFont = QLLUTStyle.ui(13, .semibold)
        let subFont = QLLUTStyle.ui(10.5)
        let lineFont = QLLUTStyle.mono(10.5)
        let maxW = max(bounds.width - 32, 80)
        var w = QLText.size(title, titleFont).width
        if let subtitle { w = max(w, QLText.size(subtitle, subFont).width) }
        for l in lines { w = max(w, QLText.size(l, lineFont).width) }
        w = min(w + 24, maxW)
        let h: CGFloat = 38 + (subtitle == nil ? 0 : 15) + CGFloat(lines.count) * 15
        let panel = NSRect(x: 12, y: 12, width: w, height: h)
        QLLUTStyle.roundedPanel(panel, fill: QLLUTStyle.overlayFill, stroke: QLLUTStyle.panelStroke)
        var y = panel.minY + 10
        QLText.draw(title, in: NSRect(x: panel.minX + 12, y: y, width: w - 24, height: 18),
                    font: titleFont, color: QLLUTStyle.text)
        y += 19
        if let subtitle {
            QLText.draw(subtitle, in: NSRect(x: panel.minX + 12, y: y, width: w - 24, height: 14),
                        font: subFont, color: QLLUTStyle.tertiaryText)
            y += 15
        }
        for l in lines {
            QLText.draw(l, in: NSRect(x: panel.minX + 12, y: y, width: w - 24, height: 14),
                        font: lineFont, color: QLLUTStyle.secondaryText)
            y += 15
        }

        // Shaper inset, bottom-right.
        if let shaper, let shaperPlot, bounds.width > 420, bounds.height > 260 {
            let inset = NSRect(x: bounds.width - 222, y: bounds.height - 162, width: 210, height: 150)
            QLLUTStyle.roundedPanel(inset, fill: QLLUTStyle.overlayFill, stroke: QLLUTStyle.panelStroke)
            QLText.draw("1D shaper · \(shaper.count)", in: NSRect(x: inset.minX + 10, y: inset.minY + 7, width: inset.width - 20, height: 13),
                        font: QLLUTStyle.ui(10, .medium), color: QLLUTStyle.secondaryText)
            let r = shaper.inputRange
            QLText.draw(QLLUTStyle.range(Double(r.lowerBound), Double(r.upperBound), digits: 3),
                        in: NSRect(x: inset.minX + 10, y: inset.maxY - 18, width: inset.width - 20, height: 12),
                        font: QLLUTStyle.mono(9), color: QLLUTStyle.tertiaryText, align: .right)
            shaperPlot.draw(in: NSRect(x: inset.minX + 10, y: inset.minY + 24, width: inset.width - 20, height: inset.height - 46),
                            context: ctx)
        }
    }
}

// MARK: - Container

/// Metal lattice plus overlay, sized to fill the Quick Look preview.
/// Small "Reset" pill, bottom-right, in the overlay card's style. Handles its own
/// clicks (tracking until mouse-up) so they never reach the Metal view as a drag.
final class QLLUT3DResetButton: NSView {
    var action: (() -> Void)?
    private var pressed = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }
    private static let label = "Reset"
    private static let font = QLLUTStyle.ui(11, .medium)

    static var preferredSize: NSSize {
        let t = QLText.size(label, font)
        return NSSize(width: ceil(t.width) + 24, height: 22)
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        // Track until mouse-up here, so the click is never forwarded to the Metal view.
        while let e = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let inside = bounds.contains(convert(e.locationInWindow, from: nil))
            if e.type == .leftMouseUp {
                pressed = false
                if inside { action?() }
                return
            }
            pressed = inside
        }
        pressed = false
    }

    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let fill = pressed ? QLLUTStyle.panelStroke : QLLUTStyle.overlayFill
        QLLUTStyle.roundedPanel(r, radius: r.height / 2, fill: fill, stroke: QLLUTStyle.panelStroke)
        let color = (hovering || pressed) ? QLLUTStyle.text : QLLUTStyle.secondaryText
        let t = QLText.size(Self.label, Self.font)
        QLText.draw(Self.label, in: NSRect(x: 0, y: (bounds.height - t.height) / 2, width: bounds.width, height: t.height),
                    font: Self.font, color: color, align: .center)
    }
}

final class QLLUT3DPreviewView: NSView {
    private var metalView: QLLUT3DMetalView?
    private var resetButton: QLLUT3DResetButton?

    init?(frame: NSRect, cube: LUT3DTable, shaper: LUT1DTable?, title: String, fileName: String) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        guard let geometry = QLLUT3DGeometry.build(cube, device: device) else { return nil }
        let local = NSRect(origin: .zero, size: frame.size)
        guard let metalView = QLLUT3DMetalView(frame: local, device: device, geometry: geometry) else { return nil }

        let n = cube.size
        var lines: [String] = []
        lines.append("3D LUT  \(n)×\(n)×\(n)")
        let lo = cube.domainMin, hi = cube.domainMax
        if lo.x == lo.y && lo.y == lo.z && hi.x == hi.y && hi.y == hi.z {
            lines.append("Domain      " + QLLUTStyle.range(Double(lo.x), Double(hi.x)))
        } else {
            lines.append("Domain min  " + QLLUT3DPreviewView.triple(lo))
            lines.append("Domain max  " + QLLUT3DPreviewView.triple(hi))
        }
        let out = cube.outputBounds
        lines.append("Output min  " + QLLUT3DPreviewView.triple(out.min))
        lines.append("Output max  " + QLLUT3DPreviewView.triple(out.max))
        if let shaper {
            let r = shaper.inputRange
            lines.append("1D shaper   \(shaper.count) samples, in " + QLLUTStyle.range(Double(r.lowerBound), Double(r.upperBound)))
        }

        super.init(frame: frame)
        metalView.autoresizingMask = [.width, .height]
        addSubview(metalView)
        let overlay = QLLUT3DOverlayView(frame: local, title: title,
                                         subtitle: nil,   // Quick Look's title bar already shows the file name
                                         lines: lines, shaper: shaper)
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)

        // Reset, bottom-right (this view is not flipped, so y = margin is the bottom).
        let size = QLLUT3DResetButton.preferredSize
        let button = QLLUT3DResetButton(frame: NSRect(x: local.maxX - size.width - 12, y: 12,
                                                      width: size.width, height: size.height))
        button.autoresizingMask = [.minXMargin, .maxYMargin]
        button.action = { [weak metalView] in metalView?.resetCamera() }
        addSubview(button)
        self.metalView = metalView
        self.resetButton = button
        metalView.onCameraChange = { [weak self] _ in self?.updateResetVisibility() }
        updateResetVisibility()
    }

    /// Reset shows only in the full Quick Look panel, and only once the camera has moved.
    private func updateResetVisibility() {
        guard let resetButton, let metalView else { return }
        let hide = QLLUTStyle.isCompact(bounds.size) || metalView.cameraState.isDefault
        if resetButton.isHidden != hide { resetButton.isHidden = hide }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        updateResetVisibility()
    }

    required init?(coder: NSCoder) { nil }

    private static func triple(_ v: SIMD3<Float>) -> String {
        "\(QLLUTStyle.number(v.x))  \(QLLUTStyle.number(v.y))  \(QLLUTStyle.number(v.z))"
    }
}
