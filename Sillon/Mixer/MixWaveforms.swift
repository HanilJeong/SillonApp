import AppKit
import SwiftUI
import SillonCore

/// La position d'une platine sur sa forme d'onde, avec le temps écoulé et le temps restant.
///
/// Dessinée par AppKit, avec sa propre horloge : en SwiftUI, chaque tic relançait la mise en page de toute la
/// fenêtre (un tiers d'un cœur pour une platine). Ici, seul ce petit rectangle se redessine.
struct MixDeckProgress: NSViewRepresentable {
    let mix: MixModel
    let deck: MixDeck

    func makeNSView(context: Context) -> DeckProgressView {
        let view = DeckProgressView()
        view.position = { [weak deck] in (deck?.position ?? 0, deck?.duration ?? 0) }
        view.onSeek = { [weak deck] time in if let deck { mix.seek(deck, to: time) } }
        return view
    }

    func updateNSView(_ view: DeckProgressView, context: Context) {
        let _ = deck.positionVersion
        view.levels = deck.waveform?.levels ?? []
        view.loop = deck.loop
        view.isPlaying = deck.isPlaying || deck.isScratching
        view.needsDisplay = true
    }
}

final class DeckProgressView: NSView {
    var position: () -> (position: TimeInterval, duration: TimeInterval) = { (0, 0) }
    var onSeek: (TimeInterval) -> Void = { _ in }
    var levels: [UInt8] = [] {
        didSet { if levels != oldValue { images = nil } }
    }
    var isPlaying = false
    /// La boucle en cours, teintée sur la vue d'ensemble.
    var loop: DeckLoop?
    private var images: (size: NSSize, played: NSImage, remaining: NSImage)?
    private var dragged: Double?
    private var timer: Timer?
    private static let leftText: CGFloat = 44, rightText: CGFloat = 50

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Theme.waveformHeight) }
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        // 10 images par seconde pendant la lecture ; rien à l’arrêt.
        timer = Timer.common(every: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.isPlaying { self.needsDisplay = true }
            }
        }
    }

    private var waveRect: NSRect {
        NSRect(x: Self.leftText, y: 0, width: max(1, bounds.width - Self.leftText - Self.rightText), height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let (current, duration) = position()
        let shown = dragged.map { $0 * duration } ?? current
        let progress = duration > 0 ? shown / duration : 0
        let rect = waveRect
        let step = Theme.waveformBarWidth + Theme.waveformBarSpacing
        let count = max(1, Int(rect.width / step))
        if levels.isEmpty {
            // Pas encore de forme d'onde : une simple barre.
            Theme.waveformRemainingNS.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4), xRadius: 2, yRadius: 2).fill()
            Theme.accentNS.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.midY - 2, width: rect.width * progress, height: 4), xRadius: 2, yRadius: 2).fill()
        } else {
            // Les barres sont dessinées une fois pour toutes dans deux images (jouée, à venir) ; à chaque image,
            // on ne fait que les poser, l'une coupée à la position.
            if images?.size != rect.size { images = makeImages(size: rect.size, count: count) }
            if let images {
                images.remaining.draw(in: rect)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: rect.width * progress, height: rect.height)).addClip()
                images.played.draw(in: rect)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        if let loop, duration > 0 {
            let from = rect.minX + rect.width * loop.start / duration, to = rect.minX + rect.width * loop.end / duration
            Theme.accentNS.withAlphaComponent(0.3).setFill()
            // Au moins 2 points de large : une boucle d'un temps dans un long morceau reste visible.
            NSRect(x: from, y: 0, width: max(to - from, 2), height: bounds.height).fill()
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small) + 1, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let elapsed = PlayerBar.timeText(shown) as NSString
        let remaining = ("-" + PlayerBar.timeText(max(0, duration - shown))) as NSString
        let size = elapsed.size(withAttributes: attributes)
        elapsed.draw(at: NSPoint(x: 0, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        let remainingSize = remaining.size(withAttributes: attributes)
        remaining.draw(at: NSPoint(x: bounds.width - remainingSize.width, y: (bounds.height - remainingSize.height) / 2), withAttributes: attributes)
    }

    private func makeImages(size: NSSize, count: Int) -> (size: NSSize, played: NSImage, remaining: NSImage) {
        let bars = WaveformScrubber.bars(levels, count: count)
        let step = Theme.waveformBarWidth + Theme.waveformBarSpacing
        func image(_ color: NSColor) -> NSImage {
            NSImage(size: size, flipped: true) { _ in
                color.setFill()
                for (index, level) in bars.enumerated() {
                    let height = max(2, size.height * level)
                    NSBezierPath(roundedRect: NSRect(x: CGFloat(index) * step, y: (size.height - height) / 2,
                                                     width: Theme.waveformBarWidth, height: height),
                                 xRadius: Theme.waveformBarWidth / 2, yRadius: Theme.waveformBarWidth / 2).fill()
                }
                return true
            }
        }
        return (size, image(Theme.accentNS), image(Theme.waveformRemainingNS))
    }

    private func fraction(_ event: NSEvent) -> Double {
        let x = convert(event.locationInWindow, from: nil).x
        return min(max(Double((x - waveRect.minX) / waveRect.width), 0), 1)
    }

    override func mouseDown(with event: NSEvent) {
        guard position().duration > 0 else { return }
        dragged = fraction(event)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragged != nil else { return }
        dragged = fraction(event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard dragged != nil else { return }
        let time = fraction(event) * position().duration
        dragged = nil
        onSeek(time)
        needsDisplay = true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { String(localized: "Position") }
    override func accessibilityValue() -> Any? {
        let (current, duration) = position()
        return duration > 0 ? Int(current / duration * 100) : 0
    }
}

/// La forme d'onde zoomée d'une platine : quelques mesures autour de la tête de lecture (le trait du milieu),
/// les graves en couleur, les temps en traits fins et les débuts de mesure en traits marqués.
struct MixDeckZoom: NSViewRepresentable {
    let mix: MixModel
    let deck: MixDeck

    func makeNSView(context: Context) -> DeckZoomView {
        let view = DeckZoomView()
        view.position = { [weak deck] in deck?.position ?? 0 }
        view.onBeginScratch = { [weak deck] motor in if let deck { mix.beginScratch(deck, motor: motor) } }
        view.onScratch = { [weak deck] seconds in if let deck { mix.scratch(deck, by: seconds) } }
        view.onEndScratch = { [weak deck] in if let deck { mix.endScratch(deck) } }
        return view
    }

    func updateNSView(_ view: DeckZoomView, context: Context) {
        let _ = deck.positionVersion
        view.detail = deck.detail
        view.beats = deck.beats
        view.loop = deck.loop
        view.bpm = deck.bpm
        view.bars = mix.zoomBars
        view.isPlaying = deck.isPlaying
        view.isScratching = deck.isScratching
        view.hasTrack = deck.track != nil
        view.needsDisplay = true
    }
}

final class DeckZoomView: NSView {
    var position: () -> TimeInterval = { 0 }
    var detail: DeckDetail?
    /// Les temps du morceau, ceux que Sync aligne.
    var beats: BeatTrack?
    /// La boucle en cours, teintée entre son début et sa fin.
    var loop: DeckLoop?
    var bpm: Double?
    var bars = 16
    var isPlaying = false
    var isScratching = false
    var hasTrack = false {
        didSet { if hasTrack != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    var onBeginScratch: (_ motor: Bool) -> Void = { _ in }
    var onScratch: (_ seconds: TimeInterval) -> Void = { _ in }
    var onEndScratch: () -> Void = {}
    private var timer: Timer?
    /// La molette ou le trackpad n'annoncent pas toujours leur fin : le scratch s'arrête après un court silence.
    private var wheelEnd: DispatchWorkItem?
    /// Les derniers mouvements de la main (instant, secondes de morceau), pour savoir à quelle vitesse elle lâche.
    private var recentMoves: [(time: TimeInterval, seconds: Double)] = []
    /// Le disque lancé glisse encore après qu'on l'a lâché.
    private var glide: Timer?

    override var isFlipped: Bool { true }

    /// Combien de points pour une seconde de morceau, à l'échelle affichée.
    private var pointsPerSecond: Double {
        Double(bounds.width) / (Double(bars * 4) * 60 / (bpm ?? 128))
    }

    override func viewDidMoveToWindow() {
        timer?.invalidate()
        timer = nil
        if window == nil { stopGlide(release: true) }
        guard window != nil else { return }
        // 30 images par seconde pendant la lecture : la forme d'onde défile sous la tête de lecture.
        timer = Timer.common(every: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.isPlaying || self.isScratching { self.needsDisplay = true }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        guard hasTrack else { return }
        guard let detail else {
            let text = String(localized: "Lecture de la forme d'onde…") as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                                                             .foregroundColor: NSColor.secondaryLabelColor]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
            return
        }
        let now = position()
        let beat = 60 / (bpm ?? 128)
        let shown = Double(bars * 4) * beat
        let pointsPerSecond = Double(bounds.width) / shown
        let middle = Double(bounds.midX)
        let height = Double(bounds.height)

        // Les barres : une colonne de 2 points, la crête en gris clair, les graves en couleur par-dessus.
        let peaks = detail.peaks, lows = detail.lows
        let rate = DeckDetail.frameRate
        let column = 2.0
        // Toutes les barres d'une couleur partent en un seul dessin : bien moins de travail 30 fois par seconde.
        var peakRects: [CGRect] = [], lowRects: [CGRect] = []
        peakRects.reserveCapacity(Int(bounds.width / column) + 1)
        lowRects.reserveCapacity(Int(bounds.width / column) + 1)
        var x = 0.0
        while x < Double(bounds.width) {
            let start = now + (x - middle) / pointsPerSecond
            let end = start + column / pointsPerSecond
            let first = max(0, Int(start * rate)), last = min(peaks.count, Int(end * rate) + 1)
            if first < last {
                var peak: Float = 0, low: Float = 0
                for index in first..<last {
                    peak = max(peak, peaks[index])
                    low = max(low, lows[index])
                }
                let peakHeight = max(1, Double(peak) * height * 0.95)
                peakRects.append(CGRect(x: x, y: (height - peakHeight) / 2, width: column - 0.5, height: peakHeight))
                let lowHeight = Double(min(low, peak)) * height * 0.95
                lowRects.append(CGRect(x: x, y: (height - lowHeight) / 2, width: column - 0.5, height: lowHeight))
            }
            x += column
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.secondaryLabelColor.withAlphaComponent(0.55).cgColor)
        context.fill(peakRects)
        context.setFillColor(Theme.accentNS.cgColor)
        context.fill(lowRects)

        // La grille : un trait par temps, plus marqué au début de chaque mesure.
        if let beats {
            for (time, index) in beats.beats(from: max(0, now - shown / 2), to: now + shown / 2) {
                let x = middle + (time - now) * pointsPerSecond
                let isBar = beats.isDownbeat(index)
                (isBar ? NSColor.labelColor.withAlphaComponent(0.8) : NSColor.labelColor.withAlphaComponent(0.25)).setFill()
                NSRect(x: x - (isBar ? 1 : 0.5), y: 0, width: isBar ? 2 : 1, height: height).fill()
            }
        }

        // La boucle : une zone teintée entre son début et sa fin, bordée d'un trait en haut et en bas.
        if let loop {
            let from = max(0, middle + (loop.start - now) * pointsPerSecond), to = min(Double(bounds.width), middle + (loop.end - now) * pointsPerSecond)
            if to > from {
                Theme.accentNS.withAlphaComponent(0.25).setFill()
                NSRect(x: from, y: 0, width: to - from, height: height).fill()
                Theme.accentNS.setFill()
                NSRect(x: from, y: 0, width: to - from, height: 2).fill()
                NSRect(x: from, y: height - 2, width: to - from, height: 2).fill()
            }
        }

        // La tête de lecture.
        NSColor.systemRed.setFill()
        NSRect(x: middle - 1, y: 0, width: 2, height: height).fill()
    }

    // MARK: Scratch : glisser à la souris ou balayer au trackpad

    override func resetCursorRects() {
        if hasTrack { addCursorRect(bounds, cursor: .openHand) }
    }

    /// La main se pose dès le premier clic, même si la fenêtre n'était pas au premier plan.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Clic : la main se pose sur le disque, qui s'arrête sous elle ; il suit la main, et repart au relâchement.
    override func mouseDown(with event: NSEvent) {
        guard hasTrack, detail != nil else { return }
        finishWheel()
        // La main rattrape un disque qui glissait encore : le scratch continue.
        stopGlide(release: false)
        recentMoves = []
        NSCursor.closedHand.push()
        onBeginScratch(false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard hasTrack, detail != nil else { return }
        // Tirer la forme d'onde vers la droite ramène le morceau en arrière, comme un disque.
        let seconds = -Double(event.deltaX) / pointsPerSecond
        recentMoves.append((event.timestamp, seconds))
        recentMoves.removeAll { event.timestamp - $0.time > 0.1 }
        onScratch(seconds)
    }

    /// La main lâche. Si elle bougeait encore, le disque est lancé : il glisse plus loin dans le morceau
    /// et ralentit jusqu'à l'arrêt (ou jusqu'à sa vitesse de lecture s'il jouait), comme un vinyle qu'on pousse.
    override func mouseUp(with event: NSEvent) {
        guard hasTrack, detail != nil else { return }
        NSCursor.pop()
        // La vitesse des 80 dernières millisecondes : une main qui s'est arrêtée avant de lâcher ne lance rien.
        let moves = recentMoves.filter { event.timestamp - $0.time <= 0.08 }
        recentMoves = []
        let base = isPlaying ? 1.0 : 0
        var speed = moves.count < 2 ? base : moves.reduce(0) { $0 + $1.seconds } / 0.08
        speed = min(max(speed, -8), 8)
        guard abs(speed - base) > 0.5 else { return onEndScratch() }
        var last = ProcessInfo.processInfo.systemUptime
        glide = Timer.common(every: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = now - last
                last = now
                // Le frottement : un freinage constant, plus un freinage qui croît avec le carré de la vitesse.
                // Un lancer fort perd vite son élan, donc il ne va pas beaucoup plus loin qu'un lancer moyen.
                let gap = speed - base
                let left = max(abs(gap) - (1 + 0.6 * gap * gap) * elapsed, 0)
                speed = base + (gap < 0 ? -left : left)
                self.onScratch(speed * elapsed)
                if left == 0 { self.stopGlide(release: true) }
            }
        }
    }

    private func stopGlide(release: Bool) {
        guard let glide else { return }
        glide.invalidate()
        self.glide = nil
        if release { onEndScratch() }
    }

    /// Balayage horizontal du trackpad : pendant la lecture, le disque continue de tourner et on le pousse
    /// ou le retient ; à l'arrêt, il suit les doigts. Une molette de souris fait pareil.
    override func scrollWheel(with event: NSEvent) {
        guard hasTrack, detail != nil else { return super.scrollWheel(with: event) }
        let points: Double
        if event.hasPreciseScrollingDeltas {
            // Un balayage vertical reste un défilement ordinaire.
            guard abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) else { return super.scrollWheel(with: event) }
            points = Double(event.scrollingDeltaX)
        } else {
            points = Double(event.scrollingDeltaY) * 8
        }
        if wheelEnd == nil {
            if points == 0 { return }
            // Les doigts rattrapent un disque lancé à la souris.
            stopGlide(release: true)
            onBeginScratch(isPlaying)
        }
        onScratch(-points / pointsPerSecond)
        wheelEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.finishWheel() }
        wheelEnd = end
        // La fin de l'élan clôt le geste tout de suite ; sinon, un court silence.
        DispatchQueue.main.asyncAfter(deadline: .now() + (event.momentumPhase == .ended ? 0 : 0.15), execute: end)
    }

    private func finishWheel() {
        guard let end = wheelEnd else { return }
        end.cancel()
        wheelEnd = nil
        onEndScratch()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { String(localized: "Forme d'onde zoomée, \(bars) mesures") }
    override func accessibilityHelp() -> String? { String(localized: "Glisser ou balayer pour scratcher") }
}

/// L'indicateur de niveau d'une voie, avant le volume (gain, EQ et effets compris), comme sur une table DJ :
/// vert, puis jaune à partir de −6 dB, rouge au-dessus de −1 dB ; la diode du haut s'allume quand le son écrête.
struct LevelMeter: NSViewRepresentable {
    let deck: MixDeck

    func makeNSView(context: Context) -> LevelMeterView {
        let view = LevelMeterView()
        view.read = { [weak deck] in deck?.deck?.readLevel() ?? (0, 0, false) }
        return view
    }

    func updateNSView(_ view: LevelMeterView, context: Context) {}
}

final class LevelMeterView: NSView {
    var read: () -> (peak: Float, rms: Float, clipped: Bool) = { (0, 0, false) }
    private var timer: Timer?
    /// Ce qui est affiché, en dB : la crête retombe doucement, comme une aiguille.
    private var shownPeak: Float = -60
    private var shownRMS: Float = -60
    private var clipUntil = Date.distantPast
    private static let floor: Float = -40

    override var isFlipped: Bool { false }

    override func viewDidMoveToWindow() {
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        timer = Timer.common(every: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let level = read()
        let peak = level.peak > 0 ? 20 * log10(level.peak) : -60
        let rms = level.rms > 0 ? 20 * log10(level.rms) : -60
        // Monte tout de suite, redescend d'environ 20 dB par seconde.
        let before = (shownPeak, shownRMS, clipUntil > Date())
        shownPeak = max(peak, shownPeak - 0.7)
        shownRMS = max(rms, shownRMS - 0.7)
        if level.clipped { clipUntil = Date().addingTimeInterval(1.5) }
        if before != (shownPeak, shownRMS, clipUntil > Date()) { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let clipHeight: CGFloat = 6
        let barArea = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - clipHeight - 2)
        NSColor.black.withAlphaComponent(0.3).setFill()
        NSBezierPath(roundedRect: barArea, xRadius: 2, yRadius: 2).fill()
        func y(_ decibels: Float) -> CGFloat {
            barArea.height * CGFloat((min(max(decibels, Self.floor), 0) - Self.floor) / -Self.floor)
        }
        // La moyenne en plein, la crête en trait fin au-dessus.
        let segments: [(from: Float, to: Float, color: NSColor)] = [(Self.floor, -6, .systemGreen), (-6, -1, .systemYellow), (-1, 0, .systemRed)]
        for segment in segments where shownRMS > segment.from {
            segment.color.setFill()
            let top = y(min(shownRMS, segment.to)), bottom = y(segment.from)
            NSRect(x: 1, y: bottom, width: barArea.width - 2, height: top - bottom).fill()
        }
        if shownPeak > Self.floor {
            (shownPeak > -1 ? NSColor.systemRed : shownPeak > -6 ? NSColor.systemYellow : NSColor.systemGreen).setFill()
            NSRect(x: 1, y: y(shownPeak) - 2, width: barArea.width - 2, height: 2).fill()
        }
        (clipUntil > Date() ? NSColor.systemRed : NSColor.black.withAlphaComponent(0.3)).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: bounds.height - clipHeight, width: bounds.width, height: clipHeight), xRadius: 2, yRadius: 2).fill()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .levelIndicator }
    override func accessibilityValue() -> Any? {
        clipUntil > Date() ? String(localized: "Écrêté") : "\(Int(shownPeak.rounded())) dB"
    }
}
