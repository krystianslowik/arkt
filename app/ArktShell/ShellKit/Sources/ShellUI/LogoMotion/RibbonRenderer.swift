import Metal
import QuartzCore
import simd
import Synchronization

/// Draws the ribbon with Metal. The CPU lays out 289 rows for a frame; the points, their normals and the shade are the
/// GPU's work. Edges are smoothed with four samples.
@MainActor
final class RibbonRenderer {
  /// What takes time to make, made off the main thread: the ribbon, its paint and the compiled shaders.
  struct Parts: Sendable {
    let mesh: Mesh
    let paint: RibbonPaint
    let pipeline: any MTLRenderPipelineState
    let device: any MTLDevice
  }

  /// The ribbon as the GPU reads it, and its motions.
  struct Mesh: Sendable {
    let ribbon: Ribbon
    let motion: LogoMotion
    let vertices: [SIMD4<UInt16>]
    let indices: [UInt16]
    let local, rest: [Float]

    init() {
      let ribbon = Ribbon(), columns = Ribbon.columns
      var vertices: [SIMD4<UInt16>] = [], indices: [UInt16] = []
      // Rows at a border of two surfaces are drawn with both, so each strip has its own vertices.
      for strip in 0..<ribbon.rowCount - 1 {
        let start = UInt16(vertices.count)
        let surface = UInt16(Ribbon.Surface.allCases.firstIndex(of: ribbon.surfaces[strip + 1]) ?? 0)
        for row in strip...strip + 1 {
          for column in 0...columns { vertices.append(SIMD4(UInt16(row), UInt16(column), surface, 0)) }
        }
        for column in 0..<UInt16(columns) {
          let a = start + column, b = a + UInt16(columns) + 1
          indices += [a, b, a + 1, a + 1, b, b + 1]
        }
      }
      func packed(_ points: [[SIMD3<Double>]]) -> [Float] {
        points.flatMap { $0.flatMap { [Float($0.x), Float($0.y), Float($0.z)] } }
      }
      self.ribbon = ribbon
      motion = LogoMotion(ribbon: ribbon)
      self.vertices = vertices
      self.indices = indices
      local = packed(ribbon.local)
      rest = packed(ribbon.rest)
    }
  }

  nonisolated static let format = MTLPixelFormat.bgra8Unorm
  private nonisolated static let samples = 4

  let ribbon: Ribbon
  let motion: LogoMotion
  let device: any MTLDevice
  /// GPU milliseconds of each frame.
  let gpuTimes = GPUFrameTimes(budgetMilliseconds: 2)
  private let queue: any MTLCommandQueue
  private let pipeline: any MTLRenderPipelineState
  private let depth: any MTLDepthStencilState
  private let paint: any MTLTexture
  private let vertices, indices, local, rest: any MTLBuffer
  private let indexCount: Int
  private var targets: (color: any MTLTexture, depth: any MTLTexture)?
  private(set) var pictures = PicturesOnTheWay()

  enum Outcome { case drawn, busy, failed }

  /// The frames handed to the screen that it has not shown yet. Counted, because `nextDrawable()` blocks its thread for
  /// up to a second when the layer has no picture free.
  final class PicturesOnTheWay: Sendable {
    private let count = Mutex(0)
    /// One of the layer's pictures is on the screen; with all the others on the way there is none to draw in.
    func isFull(of pictures: Int) -> Bool { count.withLock { $0 >= pictures - 1 } }
    func handOver() { count.withLock { $0 += 1 } }
    func wasShown() { count.withLock { $0 -= 1 } }
  }

  /// The slow part. Nil without Metal, or when something of it cannot be made.
  @concurrent
  static func makeParts(paintSide: Int) async -> Parts? {
    let signpost = ShellSignposts.signposter.beginInterval("mark.prepare")
    defer { ShellSignposts.signposter.endInterval("mark.prepare", signpost) }
    async let mesh = Mesh()
    async let paint = RibbonPaint(side: paintSide)
    guard let device = MTLCreateSystemDefaultDevice(), let pipeline = await makePipeline(device),
          let painted = await paint else { return nil }
    return Parts(mesh: await mesh, paint: painted, pipeline: pipeline, device: device)
  }

  @concurrent
  private static func makePipeline(_ device: any MTLDevice) async -> (any MTLRenderPipelineState)? {
    guard let library = try? await device.makeLibrary(source: RibbonShaders.source, options: nil) else { return nil }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "ribbonVertex")
    descriptor.fragmentFunction = library.makeFunction(name: "ribbonFragment")
    descriptor.rasterSampleCount = samples
    descriptor.depthAttachmentPixelFormat = .depth32Float
    let color = descriptor.colorAttachments[0]
    color?.pixelFormat = format
    color?.isBlendingEnabled = true
    color?.sourceRGBBlendFactor = .one
    color?.sourceAlphaBlendFactor = .one
    color?.destinationRGBBlendFactor = .oneMinusSourceAlpha
    color?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    return try? await device.makeRenderPipelineState(descriptor: descriptor)
  }

  init?(_ parts: Parts) {
    let mesh = parts.mesh, device = parts.device
    func buffer<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
      device.makeBuffer(bytes: values, length: MemoryLayout<T>.stride * values.count, options: .storageModeShared)
    }
    let side = parts.paint.side, texture = MTLTextureDescriptor()
    texture.textureType = .type2DArray
    texture.pixelFormat = Self.format
    texture.width = side
    texture.height = side
    texture.arrayLength = parts.paint.slices.count
    let state = MTLDepthStencilDescriptor()
    state.depthCompareFunction = .lessEqual
    state.isDepthWriteEnabled = true
    guard let queue = device.makeCommandQueue(), let depth = device.makeDepthStencilState(descriptor: state),
          let paint = device.makeTexture(descriptor: texture), let vertexBuffer = buffer(mesh.vertices),
          let indexBuffer = buffer(mesh.indices), let local = buffer(mesh.local),
          let rest = buffer(mesh.rest) else { return nil }
    for (slice, pixels) in parts.paint.slices.enumerated() {
      paint.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, slice: slice, withBytes: pixels,
                    bytesPerRow: side * 4, bytesPerImage: 0)
    }
    ribbon = mesh.ribbon
    motion = mesh.motion
    self.device = device
    self.queue = queue
    pipeline = parts.pipeline
    self.depth = depth
    self.paint = paint
    self.vertices = vertexBuffer
    self.indices = indexBuffer
    self.local = local
    self.rest = rest
    indexCount = mesh.indices.count
  }

  /// Where the mark's 456 grid lies in the target, in pixels.
  struct Placement: Equatable {
    var scale: Double
    var origin: SIMD2<Double>
  }

  /// Encodes one frame. Nil when Metal has no memory for it.
  func encode(_ shape: RibbonShape, at placement: Placement, into target: any MTLTexture) -> (any MTLCommandBuffer)? {
    let pose = ribbon.pose(shape)
    var rows: [SIMD4<Float>] = [], extras: [SIMD4<Float>] = []
    rows.reserveCapacity(pose.count * 4)
    extras.reserveCapacity(pose.count)
    for (index, row) in pose.enumerated() {
      let place = ribbon.along[index]
      rows.append(SIMD4(SIMD4(row.center, ribbon.outlineShare(index, fold: row.fold))))
      rows.append(SIMD4(SIMD4(row.axes[0], place)))
      rows.append(SIMD4(SIMD4(row.axes[1], ribbon.freeWidths[index])))
      rows.append(SIMD4(SIMD4(row.axes[2], shape.settle(place, row.fold))))
      extras.append(SIMD4(Float(row.fold), Float(ribbon.widths[index]), 0, 0))
    }
    let width = Double(target.width), height = Double(target.height), scale = placement.scale
    let uniforms = [
      SIMD4<Float>(Float(2 * scale / width), Float(-2 * scale / height),
                   Float(2 * placement.origin.x / width - 1), Float(1 - 2 * placement.origin.y / height)),
      SIMD4<Float>(Float(shape.cover), Float(shape.perspective), Float(0.6 / scale), 0),
    ]
    var rowCount = Int32(pose.count), halfWidth = Float(ribbon.widths[0] / 2)
    guard let (color, depthTexture) = targets(for: target),
          let rowBuffer = device.makeBuffer(bytes: rows, length: MemoryLayout<SIMD4<Float>>.stride * rows.count),
          let extraBuffer = device.makeBuffer(bytes: extras, length: MemoryLayout<SIMD4<Float>>.stride * extras.count),
          let commands = queue.makeCommandBuffer() else { return nil }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = color
    pass.colorAttachments[0].resolveTexture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .multisampleResolve
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.depthAttachment.texture = depthTexture
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
    encoder.setRenderPipelineState(pipeline)
    encoder.setDepthStencilState(depth)
    for (index, buffer) in [vertices, local, rest, rowBuffer, extraBuffer].enumerated() {
      encoder.setVertexBuffer(buffer, offset: 0, index: index)
    }
    let size = MemoryLayout<SIMD4<Float>>.stride * uniforms.count
    encoder.setVertexBytes(uniforms, length: size, index: 5)
    encoder.setVertexBytes(&rowCount, length: MemoryLayout<Int32>.stride, index: 6)
    encoder.setFragmentBytes(uniforms, length: size, index: 0)
    encoder.setFragmentBytes(&halfWidth, length: MemoryLayout<Float>.stride, index: 1)
    encoder.setFragmentTexture(paint, index: 0)
    encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indices,
                                  indexBufferOffset: 0)
    encoder.endEncoding()
    let times = gpuTimes
    commands.addCompletedHandler { buffer in
      let milliseconds = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
      if milliseconds > 0 { times.record(milliseconds) }
    }
    return commands
  }

  /// Draws a frame together with the layer changes of the current transaction, so the still mark and the ribbon change
  /// places in one screen refresh. The layer has `presentsWithTransaction` on. When the screen is behind, the frame is
  /// left out and the last picture stays: the main thread does not wait for a free one.
  func draw(_ shape: RibbonShape, at placement: Placement, in layer: CAMetalLayer) -> Outcome {
    guard !pictures.isFull(of: layer.maximumDrawableCount) else { return .busy }
    guard let drawable = layer.nextDrawable(), let commands = encode(shape, at: placement, into: drawable.texture)
    else { return .failed }
    let pictures = pictures
    pictures.handOver()
    drawable.addPresentedHandler { _ in pictures.wasShown() }
    commands.commit()
    commands.waitUntilScheduled()
    drawable.present()
    return .drawn
  }

  /// The textures of the four samples, kept while the size stays.
  private func targets(for target: any MTLTexture) -> (color: any MTLTexture, depth: any MTLTexture)? {
    if let targets, targets.color.width == target.width, targets.color.height == target.height { return targets }
    func make(_ format: MTLPixelFormat) -> (any MTLTexture)? {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: target.width,
                                                                height: target.height, mipmapped: false)
      descriptor.textureType = .type2DMultisample
      descriptor.sampleCount = Self.samples
      descriptor.usage = .renderTarget
      descriptor.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
      return device.makeTexture(descriptor: descriptor)
    }
    guard let color = make(Self.format), let depth = make(.depth32Float) else { return nil }
    targets = (color, depth)
    return targets
  }

  /// Between two motions: gives the size-dependent memory back, and forgets the pictures of the layer that is gone.
  func endMotion() {
    targets = nil
    pictures = PicturesOnTheWay()
  }
}
