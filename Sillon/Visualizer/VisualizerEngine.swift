import Metal
import SillonCore
import simd

/// Ce qu'il faut pour dessiner sur la carte graphique, préparé une fois pour tous les visualiseurs.
final class VisualizerRenderer {
    static let shared = VisualizerRenderer()
    /// Les images gardées d'une image à l'autre sont en nombres à virgule : sur 8 bits,
    /// les traînées ne s'éteignaient jamais tout à fait et laissaient un voile gris.
    static let feedbackFormat = MTLPixelFormat.rgba16Float

    let device: MTLDevice
    let queue: MTLCommandQueue
    /// Le plasma et le spectre de l'égaliseur : chaque pixel est calculé à part, d'un seul coup.
    let plasma: MTLRenderPipelineState
    let spectrum: MTLRenderPipelineState
    /// Rétroaction, étape 1 : l'image précédente, déplacée et un peu éteinte.
    let warp: MTLRenderPipelineState
    /// Étape 2 : les ondes et les formes, tracées par-dessus.
    let lines: MTLRenderPipelineState
    /// Étape 3 : l'image à l'écran, avec ses effets (miroir, reflet, couleurs).
    let composite: MTLRenderPipelineState

    private init?() {
        // Les dessins sont compilés au lancement : l'outil qui les compile à l'avance n'est pas fourni avec Xcode.
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: visualizerShaders, options: nil) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, format: MTLPixelFormat, lighten: Bool = false) -> MTLRenderPipelineState? {
            let description = MTLRenderPipelineDescriptor()
            description.vertexFunction = library.makeFunction(name: vertex)
            description.fragmentFunction = library.makeFunction(name: fragment)
            let color = description.colorAttachments[0]!
            color.pixelFormat = format
            if lighten {
                // Les traits éclaircissent ce qu'il y a dessous, sans jamais dépasser le blanc.
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .one
                color.destinationRGBBlendFactor = .oneMinusSourceColor
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: description)
        }
        guard let plasma = pipeline("fullscreen", "plasma", format: .bgra8Unorm),
              let spectrum = pipeline("fullscreen", "spectrum", format: .bgra8Unorm),
              let warp = pipeline("fullscreen", "warp", format: Self.feedbackFormat),
              let lines = pipeline("lineVertex", "lineFragment", format: Self.feedbackFormat, lighten: true),
              let composite = pipeline("fullscreen", "composite", format: .bgra8Unorm) else { return nil }
        self.device = device
        self.queue = queue
        self.plasma = plasma
        self.spectrum = spectrum
        self.warp = warp
        self.lines = lines
        self.composite = composite
    }
}

// Les réglages de chaque étape, dans l'ordre exact où les dessins les lisent.

private struct PlasmaUniforms {
    var phase: Float
    var bass: Float
}

private struct WarpUniforms {
    var tint: SIMD4<Float>
    var center: SIMD2<Float>
    var shift: SIMD2<Float>
    var stretch: SIMD2<Float>
    var aspect: Float
    var zoom: Float
    var zoomPower: Float
    var zoomRadial: Float
    var rotation: Float
    var swirl: Float
    var warp: Float
    var warpScale: Float
    var time: Float
    var wraps: Int32
}

private struct CompositeUniforms {
    var aspect: Float
    var gamma: Float
    var echo: Float
    var echoZoom: Float
    var hue: Float
    var echoFlip: Int32
    var mirror: Int32
}

/// Ce dont les visuels se souviennent d'une image à l'autre : le son lissé, et les deux images de la rétroaction.
final class VisualizerState {
    private(set) var bands = [Float](repeating: 0, count: AudioSpectrum.bandCount)
    /// La crête de chaque barre du spectre, qui retombe lentement.
    private var peaks = [Float](repeating: 0, count: AudioSpectrum.bandCount)
    private var waveform = [Float](repeating: 0, count: AudioSpectrum.waveformCount)
    private var level: Float = 0
    private var bass: Float = 0
    /// Le temps du plasma : il avance plus vite quand la musique est forte.
    private var phase: Double = 0
    private var lastTime: TimeInterval?
    /// La durée de la dernière image : les mouvements sont réglés pour 60 images par seconde, on les ajuste.
    private var elapsed: Double = 1 / 60
    private(set) var pulse = AudioPulse()
    /// Graves, médiums et aigus des dernières secondes, pour savoir ce qui est « fort » pour ce morceau.
    private var average: SIMD3<Float>?
    private var sinceBeat: Double = 1
    /// On lit l'une pendant qu'on écrit l'autre, puis elles échangent leurs rôles.
    private var previous: MTLTexture?
    private var next: MTLTexture?

    /// Lisse le son : ça monte vite, ça redescend doucement, comme les vumètres.
    func advance(to time: TimeInterval, with spectrum: AudioSpectrum) {
        elapsed = min(max(lastTime.map { time - $0 } ?? 1 / 60, 0), 0.1)
        lastTime = time
        let fall = Float(elapsed) * 1.6
        for index in bands.indices {
            let target = spectrum.bands[index]
            bands[index] = target > bands[index] ? bands[index] + (target - bands[index]) * 0.6 : max(target, bands[index] - fall)
            peaks[index] = max(bands[index], peaks[index] - Float(elapsed) * 0.5)
        }
        level += (spectrum.level - level) * 0.3
        bass = spectrum.bass > bass ? spectrum.bass : max(spectrum.bass, bass - fall * 1.5)
        // Un peu lissée, l'onde se trace sans hachures.
        let raw = spectrum.waveform
        waveform = raw.indices.map { index in
            (raw[max(index - 1, 0)] + 2 * raw[index] + raw[min(index + 1, raw.count - 1)]) / 4
        }
        phase += elapsed * (0.4 + Double(level) * 2.5)
        advancePulse(spectrum.bands)
    }

    /// Graves, médiums et aigus comparés à ce qu'ils sont d'habitude dans ce morceau : 1, c'est normal ; 2, deux fois plus fort.
    private func advancePulse(_ bands: [Float]) {
        // Les bandes sont en décibels (0 à 1 pour 60 dB) : on repasse en amplitude, où « deux fois plus fort » a un sens.
        func amplitude(_ range: Range<Int>) -> Float {
            range.reduce(0) { $0 + pow(10, bands[$1] * 3) } / Float(range.count)
        }
        let now = SIMD3(amplitude(0..<15), amplitude(15..<34), amplitude(34..<48))
        let seconds = Float(elapsed)
        var average = self.average ?? now
        average += (now - average) * min(1, seconds / 2)
        self.average = average
        let relative = simd_clamp(now / simd_max(average, SIMD3(repeating: 1)), SIMD3(repeating: 0), SIMD3(repeating: 3))
        let smoothing = min(1, seconds / 0.3)
        pulse.bass = relative.x
        pulse.mid = relative.y
        pulse.treble = relative.z
        pulse.slowBass += (relative.x - pulse.slowBass) * smoothing
        pulse.slowMid += (relative.y - pulse.slowMid) * smoothing
        pulse.slowTreble += (relative.z - pulse.slowTreble) * smoothing
        // Un coup de grosse caisse : les graves sautent au-dessus de leur niveau récent.
        sinceBeat += elapsed
        if relative.x > 1.3, relative.x > pulse.slowBass * 1.15, sinceBeat > 0.25 {
            pulse.beat = 1
            sinceBeat = 0
        } else {
            pulse.beat = max(0, pulse.beat - seconds * 4)
        }
        pulse.time += elapsed
    }

    /// Dessine une image du style voulu dans `screen`, de `size` pixels (`points` : la même taille, en points).
    func render(_ style: VisualizerStyle, renderer: VisualizerRenderer, commands: MTLCommandBuffer,
                screen: MTLRenderPassDescriptor, size: CGSize, points: CGSize) {
        guard let rules = style.rules else {
            // Le plasma et le spectre n'ont pas de mémoire : en revenant à un visuel à rétroaction, on repart du noir.
            previous = nil
            next = nil
            drawAtOnce(style, renderer: renderer, commands: commands, screen: screen, points: points)
            return
        }
        let frame = rules(pulse)
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0, let target = feedbackTarget(renderer, width: width, height: height) else { return }

        // 1 et 2 : l'image précédente déplacée, puis les traits par-dessus, dans la nouvelle image.
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = previous == nil ? .clear : .dontCare
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let aspect = Float(width) / Float(height)
        if let previous {
            let steps = Float(elapsed * 60)
            func power(_ value: SIMD2<Float>) -> SIMD2<Float> { SIMD2(pow(value.x, steps), pow(value.y, steps)) }
            let tint = frame.tint * frame.decay
            var warp = WarpUniforms(tint: SIMD4(pow(tint.x, steps), pow(tint.y, steps), pow(tint.z, steps), 1),
                                    center: frame.center, shift: frame.shift * steps, stretch: power(frame.stretch),
                                    aspect: aspect, zoom: frame.zoom, zoomPower: steps, zoomRadial: frame.zoomRadial,
                                    rotation: frame.rotation * steps, swirl: frame.swirl * steps, warp: frame.warp * steps,
                                    warpScale: frame.warpScale, time: Float(pulse.time), wraps: frame.wraps ? 1 : 0)
            encoder.setRenderPipelineState(renderer.warp)
            encoder.setFragmentBytes(&warp, length: MemoryLayout<WarpUniforms>.stride, index: 0)
            encoder.setFragmentTexture(previous, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        let lines = segments(of: frame, width: Float(width), height: Float(height))
        if !lines.isEmpty, let buffer = renderer.device.makeBuffer(bytes: lines, length: lines.count * 4) {
            var pixels = SIMD2(Float(width), Float(height))
            encoder.setRenderPipelineState(renderer.lines)
            encoder.setVertexBytes(&pixels, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            encoder.setVertexBuffer(buffer, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: lines.count / 9)
        }
        encoder.endEncoding()

        // 3 : la nouvelle image à l'écran, avec ses effets.
        guard let screenEncoder = commands.makeRenderCommandEncoder(descriptor: screen) else { return }
        var composite = CompositeUniforms(aspect: aspect, gamma: frame.gamma, echo: frame.echo, echoZoom: frame.echoZoom,
                                          hue: frame.hue, echoFlip: frame.echoFlip, mirror: frame.mirror)
        screenEncoder.setRenderPipelineState(renderer.composite)
        screenEncoder.setFragmentBytes(&composite, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
        screenEncoder.setFragmentTexture(target, index: 0)
        screenEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        screenEncoder.endEncoding()
        swap(&previous, &next)
    }

    /// Le plasma ou le spectre : chaque pixel calculé d'après le son de l'instant, sans image précédente.
    private func drawAtOnce(_ style: VisualizerStyle, renderer: VisualizerRenderer, commands: MTLCommandBuffer,
                            screen: MTLRenderPassDescriptor, points: CGSize) {
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: screen) else { return }
        if style == .spectrum {
            var size = SIMD2(Float(points.width), Float(points.height))
            encoder.setRenderPipelineState(renderer.spectrum)
            encoder.setFragmentBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            encoder.setFragmentBytes(peaks, length: peaks.count * 4, index: 2)
        } else {
            var uniforms = PlasmaUniforms(phase: Float(phase.truncatingRemainder(dividingBy: 10_000)), bass: bass)
            encoder.setRenderPipelineState(renderer.plasma)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PlasmaUniforms>.stride, index: 0)
        }
        encoder.setFragmentBytes(bands, length: bands.count * 4, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// L'image où écrire, à la bonne taille. Après un changement de taille, l'ancienne image est encore lue une fois,
    /// étirée : le visuel continue au lieu de repartir du noir.
    private func feedbackTarget(_ renderer: VisualizerRenderer, width: Int, height: Int) -> MTLTexture? {
        if let next, next.width == width, next.height == height { return next }
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: VisualizerRenderer.feedbackFormat,
                                                                   width: width, height: height, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead]
        description.storageMode = .private
        next = renderer.device.makeTexture(descriptor: description)
        return next
    }

    // MARK: Les traits

    /// Les segments à tracer pour les ondes et les formes de l'image : 9 nombres chacun (a, b, couleur, demi-épaisseur), en pixels.
    private func segments(of frame: FeedbackFrame, width: Float, height: Float) -> [Float] {
        var data = [Float]()
        data.reserveCapacity(frame.waves.count * 2 * 256 * 9 + frame.shapes.count * 2 * 16 * 9)
        let middle = SIMD2(width, height) / 2
        func add(_ points: [SIMD2<Float>], closed: Bool, color: SIMD3<Float>, alpha: Float, thickness: Float) {
            guard points.count > 1 else { return }
            let pixels = points.map { middle + $0 * height }
            let halfWidth = max(0.75, thickness / 2 * height / 1080)
            // Un halo large et pâle, puis le trait lui-même.
            for (width, strength) in [(halfWidth * 4, alpha * 0.2), (halfWidth, alpha)] {
                for index in 0..<(closed ? pixels.count : pixels.count - 1) {
                    let a = pixels[index], b = pixels[(index + 1) % pixels.count]
                    data += [a.x, a.y, b.x, b.y, color.x, color.y, color.z, strength, width]
                }
            }
        }
        for wave in frame.waves {
            let shape = points(of: wave)
            add(shape.points, closed: shape.closed, color: wave.color, alpha: wave.alpha, thickness: wave.thickness)
        }
        for shape in frame.shapes {
            let corners = (0..<max(shape.sides, 3)).map { index in
                let angle = shape.angle + Float(index) / Float(max(shape.sides, 3)) * 2 * .pi
                return shape.position + shape.radius * SIMD2(cos(angle), sin(angle))
            }
            add(corners, closed: true, color: shape.color, alpha: shape.alpha, thickness: shape.thickness)
        }
        return data
    }

    /// Le tracé d'une onde, en hauteurs d'image depuis le milieu (x vers la droite, y vers le bas).
    private func points(of wave: Wave) -> (points: [SIMD2<Float>], closed: Bool) {
        let rotation = simd_float2x2(SIMD2(cos(wave.angle), sin(wave.angle)), SIMD2(-sin(wave.angle), cos(wave.angle)))
        switch wave.kind {
        case .circle:
            // Les 64 derniers points se fondent dans les premiers : le cercle se referme sans saut.
            let count = 192
            return ((0..<count).map { index in
                let value = index < 64 ? waveform[192 + index] + (waveform[index] - waveform[192 + index]) * Float(index) / 64 : waveform[index]
                let angle = wave.angle + Float(index) / Float(count) * 2 * .pi
                return wave.position + (wave.size + wave.amplitude * value) * SIMD2(cos(angle), sin(angle))
            }, true)
        case .line:
            return (waveform.indices.map { index in
                let x = (Float(index) / Float(waveform.count - 1) - 0.5) * wave.size
                return wave.position + rotation * SIMD2(x, wave.amplitude * waveform[index])
            }, false)
        case .loop:
            // Le son à un instant contre le son un peu plus tard : des boucles qui changent avec le timbre.
            let lag = 12
            return ((0..<(waveform.count - lag)).map { index in
                wave.position + rotation * SIMD2(waveform[index], waveform[index + lag]) * wave.size
            }, false)
        case .spectrum:
            // Les bandes de fréquences en rayons, de part et d'autre : une fleur symétrique.
            let count = bands.count * 2
            let smooth = bands.indices.map { index in
                (bands[max(index - 1, 0)] + 2 * bands[index] + bands[min(index + 1, bands.count - 1)]) / 4
            }
            return ((0..<count).map { index in
                let band = smooth[index < bands.count ? index : count - 1 - index]
                let angle = wave.angle + Float(index) / Float(count) * 2 * .pi
                return wave.position + (wave.size + wave.amplitude * band * band) * SIMD2(cos(angle), sin(angle))
            }, true)
        }
    }
}
