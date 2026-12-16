import AppKit
import PDFKit
import QuartzCore

/// The typeset cards of opened comments. They are drawn by Lemma on screen only,
/// inside PDFKit's scrolling document view (so they scroll with the page and pass
/// under the glass toolbar like the paper); the file holds just the standard note.
final class CommentCards {
    private weak var reader: ReaderView?
    private var cards: [ObjectIdentifier: CardView] = [:]
    private var boxes: [ObjectIdentifier: ForeignTextView] = [:]
    private var noteIcons: [ObjectIdentifier: NoteIconView] = [:]
    private var linkView: PassageLinkView?
    private var observers: [NSObjectProtocol] = []
    private var layouts: [ObjectIdentifier: (key: String, layout: NoteLayout)] = [:]

    /// Whether a comment's card is open (view state, owned by the window controller).
    var isOpen: (PDFAnnotation) -> Bool = { _ in false }
    /// Where a card sits on its page (top-left) and how wide its column is, in page points.
    var placement: (PDFAnnotation, PDFPage) -> (topLeft: CGPoint, width: CGFloat) = { a, _ in
        (CGPoint(x: a.bounds.maxX + 8, y: a.bounds.maxY), Settings.maxWidth)
    }
    /// Notes the reader just opened: their cards grow out of the icon (once; not when they
    /// merely scroll back into view or open with the document).
    var justOpened = Set<ObjectIdentifier>()
    /// Cards still folding back into their icons.
    private var folding = [ObjectIdentifier: CardView]()
    /// The selected comment (ring and passage outline).
    weak var selected: PDFAnnotation?
    /// The comment being edited (its card gives way to the editor).
    weak var editing: PDFAnnotation?
    /// Called after every sync, so the editor can follow its card.
    var onSync: (() -> Void)?
    /// Where cards go is cached (it is in page space, so scrolling and zooming don't change it);
    /// this drops the cache after anything that can move a card.
    var onPlacementsChanged: (() -> Void)?
    func placementsChanged() { onPlacementsChanged?() }

    init(reader: ReaderView) { self.reader = reader }

    func attach() {
        guard observers.isEmpty, let reader else { return }
        let nc = NotificationCenter.default
        let sync: (Notification) -> Void = { [weak self] _ in self?.sync() }
        reader.postsFrameChangedNotifications = true
        observers.append(nc.addObserver(forName: NSView.frameDidChangeNotification, object: reader, queue: .main, using: sync))
        if let clip = reader.documentView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            observers.append(nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main, using: sync))
        }
        for name in [Notification.Name.PDFViewScaleChanged, .PDFViewDisplayModeChanged, .PDFViewDocumentChanged,
                     .PDFViewDisplayBoxChanged, .PDFViewPageChanged] {
            observers.append(nc.addObserver(forName: name, object: reader, queue: .main, using: sync))
        }
    }

    func reset() {
        cards.values.forEach { $0.removeFromSuperview() }
        boxes.values.forEach { $0.removeFromSuperview() }
        noteIcons.values.forEach { $0.removeFromSuperview() }
        linkView?.removeFromSuperview(); linkView = nil
        cards = [:]; boxes = [:]; noteIcons = [:]; layouts = [:]
        placementsChanged()
        sync()
    }

    // MARK: Layout

    func layout(for a: PDFAnnotation, page: PDFPage) -> NoteLayout {
        layout(for: a, page: page, width: placement(a, page).width)
    }

    /// The typeset note for a given card width (does not consult placement).
    func layout(for a: PDFAnnotation, page: PDFPage, width: CGFloat) -> NoteLayout {
        let preamble = Settings.preamble(for: page.document)
        let key = "\(Comments.source(a))\u{0}\(preamble)\u{0}\(width)\u{0}\(Settings.fontSize)\u{0}\(Settings.proseFont.rawValue)"
        if let c = layouts[ObjectIdentifier(a)], c.key == key { return c.layout }
        let l = NoteLayout(source: Comments.source(a), preamble: preamble, fontSize: Settings.fontSize,
                           maxWidth: max(40, width - 2 * CardStyle.padX))
        layouts[ObjectIdentifier(a)] = (key, l)
        return l
    }

    static func author(of a: PDFAnnotation) -> String? { Comments.isMine(a) ? nil : a.userName }

    /// The open card's rectangle in page space.
    func cardRect(for a: PDFAnnotation, page: PDFPage) -> CGRect {
        let p = placement(a, page)
        let size = CardStyle.size(for: layout(for: a, page: page), author: CommentCards.author(of: a), fontSize: Settings.fontSize)
        return CGRect(x: p.topLeft.x, y: p.topLeft.y - size.height, width: size.width, height: size.height)
    }

    /// Where PDFKit draws its note icon for a commented passage (page space): just above the
    /// top-right corner of the highlight, as in Preview. It scales with the page (about 13 pt).
    func iconRect(for a: PDFAnnotation) -> CGRect? {
        guard a.type != "Text", Comments.markupTypes.contains(a.type ?? "") else { return nil }
        return Comments.passageIcon(a)
    }

    /// The topmost open card under a page point.
    func card(at point: CGPoint, on page: PDFPage) -> PDFAnnotation? {
        page.annotations.reversed().first { a in
            Comments.hasCard(a) && isOpen(a) && a !== editing && cardRect(for: a, page: page).contains(point)
        }
    }

    /// The point an open card reaches toward its note with, when it sits right beside the icon
    /// (or, failing that, its passage).
    func tail(for a: PDFAnnotation, card: CGRect) -> CardTail? {
        var anchors: [CGRect] = []
        if a.type == "Text" { anchors = [Comments.stickyIcon(a)] } else {
            if let i = iconRect(for: a) { anchors.append(i) }
            anchors += Comments.lineRects(of: a)
        }
        return CardTail.toward(anchors, from: card)
    }

    // MARK: Sync

    private var resyncPending = false
    /// Turns waited in a row for PDFKit to list the pages in view (a hidden window lists none ever).
    private var resyncTries = 0
    static let debugTiming = ProcessInfo.processInfo.environment["LEMMA_DEBUG_ICONTIMING"] != nil

    /// The pages in view, worked out from where they are rather than asked of PDFKit: right after a
    /// jump (outline, link, next note) PDFKit reports the move before it lists the pages now in view,
    /// and lists none until a later turn of the run loop. Placed from geometry, icons and cards reach
    /// the screen in the same frame as the page. A little around the view counts (a card or icon of
    /// a page just out of sight can reach into it).
    private func pagesInView(_ reader: ReaderView, _ doc: PDFDocument) -> [PDFPage] {
        guard doc.pageCount > 0 else { return [] }
        // A page or two at a time: pages not shown have no place on screen to measure.
        guard reader.displayMode.isContinuous else {
            let v = reader.visiblePages
            // Not listed yet: the page PDFKit turned to now, and the rest once it lists them.
            return v.isEmpty ? reader.currentPage.map { [$0] } ?? [] : v
        }
        let area = reader.bounds.insetBy(dx: -60, dy: -60)
        let probes = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.minY), CGPoint(x: area.midX, y: area.midY),
                      CGPoint(x: area.minX, y: area.maxY), CGPoint(x: area.maxX, y: area.maxY)]
        let hit = probes.compactMap { reader.page(for: $0, nearest: true) }.map { doc.index(for: $0) }.filter { $0 != NSNotFound }
        // Two pages either side of the ones under the corners (two-up spreads), measured one by one.
        let range = hit.isEmpty ? 0...(doc.pageCount - 1)
            : max(0, hit.min()! - 2)...min(doc.pageCount - 1, hit.max()! + 2)
        return range.compactMap { i in
            guard let page = doc.page(at: i) else { return nil }
            return reader.convert(page.bounds(for: reader.displayBox), from: page).intersects(area) ? page : nil
        }
    }

    func sync() {
        guard let reader, let doc = reader.document else { return }
        let pages = reader.notesHidden ? [] : pagesInView(reader, doc)
        // Once PDFKit lists the pages in view (a turn or so after a jump), once more, in case the
        // geometry it gave in the meantime was not yet final.
        if reader.visiblePages.isEmpty, !pages.isEmpty, resyncTries < 5 {
            if !resyncPending {
                resyncPending = true
                resyncTries += 1
                DispatchQueue.main.async { [weak self] in self?.resyncPending = false; self?.sync() }
            }
        } else if !reader.visiblePages.isEmpty { resyncTries = 0 }
        if CommentCards.debugTiming {
            print(String(format: "sync %.6f vis %@ pages %@", CACurrentMediaTime(), "\(reader.visiblePages.map { doc.index(for: $0) + 1 })", "\(pages.map { doc.index(for: $0) + 1 })"))
        }
        let host = reader.pageLayer
        var seen = Set<ObjectIdentifier>()
        var seenIcons = Set<ObjectIdentifier>()
        let visible = host.convert(reader.bounds, from: reader).insetBy(dx: -60, dy: -60)
        if !reader.notesHidden {
            for page in pages where doc.index(for: page) != NSNotFound {
                func toHost(_ p: CGPoint) -> CGPoint { host.convert(reader.convert(p, from: page), from: reader) }
                let o = toHost(.zero), ex = toHost(CGPoint(x: 1, y: 0)), ey = toHost(CGPoint(x: 0, y: 1))
                let map = CGAffineTransform(a: ex.x - o.x, b: ex.y - o.y, c: ey.x - o.x, d: ey.y - o.y, tx: o.x, ty: o.y)
                for a in page.annotations {
                    // Text boxes from other apps that contain LaTeX are typeset in place.
                    if a.type == "FreeText", ForeignTextView.hasMath(a.contents) {
                        let rect = a.bounds.applying(map).integral
                        guard rect.intersects(visible) else { continue }
                        let id = ObjectIdentifier(a); seen.insert(id)
                        let v = boxes[id] ?? { let v = ForeignTextView(annotation: a); host.addSubview(v); boxes[id] = v; return v }()
                        v.update(frame: rect, map: map, preamble: Settings.preamble(for: doc))
                        continue
                    }
                    guard Comments.hasCard(a) else { continue }
                    // Every note shows the icon Preview shows beside a marked passage with a note, drawn
                    // by Lemma: PDFKit draws a sticky note as a jagged bitmap (black with no colour), and
                    // draws its passage icon only on some systems and only after it reloads the note.
                    // The file is untouched.
                    let f = (a.type == "Text" ? Comments.stickyIcon(a) : Comments.passageIcon(a)).applying(map)
                    if f.intersects(visible) {
                        let id = ObjectIdentifier(a); seenIcons.insert(id)
                        if CommentCards.debugTiming, noteIcons[id] == nil { print(String(format: "icon new %.6f", CACurrentMediaTime())) }
                        let v = noteIcons[id] ?? NoteIconView()
                        noteIcons[id] = v
                        v.annotation = a
                        if v.isHidden { v.isHidden = false }
                        // Under every open card, as PDFKit's icon is (a card over its icon hides it).
                        if v.superview !== host {
                            if let card = host.subviews.first(where: { $0 is CardView }) { host.addSubview(v, positioned: .below, relativeTo: card) }
                            else { host.addSubview(v) }
                        }
                        if v.frame != f { v.frame = f }
                        v.color = Comments.color(a)
                    }
                    guard isOpen(a), a !== editing else { continue }
                    let r = cardRect(for: a, page: page)
                    let tail = self.tail(for: a, card: r)
                    let cover = tail.map { r.union(CGRect(origin: $0.tip, size: .zero)) } ?? r
                    let rect = cover.applying(map).insetBy(dx: -CardView.room, dy: -CardView.room).integral
                    guard rect.intersects(visible) else { continue }
                    let id = ObjectIdentifier(a); seen.insert(id)
                    var fresh = false
                    let v = cards[id] ?? {
                        // Opened again while still folding away: the old one goes at once, so two never overlap.
                        folding.removeValue(forKey: id)?.removeFromSuperview()
                        let v = CardView(annotation: a)
                        host.addSubview(v)
                        cards[id] = v
                        fresh = true
                        return v
                    }()
                    if v.superview !== host { host.addSubview(v) }
                    v.update(frame: rect, map: map, card: r, tail: tail, layout: layout(for: a, page: page),
                             color: Comments.color(a), author: CommentCards.author(of: a), selected: a === selected)
                    // It grows out of its icon (or the passage), and folds back into it.
                    if fresh && justOpened.contains(id) { v.appear(from: (tail?.tip ?? CGPoint(x: r.minX, y: r.maxY)).applying(map)) }
                }
            }
        }
        justOpened.removeAll()
        for (id, v) in cards where !seen.contains(id) {
            cards[id] = nil
            let a = v.annotation
            // Closed (not scrolled away or turned into the editor): it folds back into its icon.
            if !reader.notesHidden, a.page != nil, a !== editing, !isOpen(a), v.window != nil {
                folding[id] = v
                v.disappear()
            } else { v.removeFromSuperview() }
        }
        folding = folding.filter { $0.value.superview != nil }
        for (id, v) in boxes where !seen.contains(id) { v.removeFromSuperview(); boxes[id] = nil }
        // Icons out of view are kept, hidden, so coming back to a page (or jumping to it again) only
        // moves them; those of notes gone from their page go, and so do the rest past a few hundred.
        for (id, v) in noteIcons where !seenIcons.contains(id) {
            if v.annotation?.page == nil || noteIcons.count > 400 { v.removeFromSuperview(); noteIcons[id] = nil }
            else if !v.isHidden { v.isHidden = true }
        }
        hideNativeIcons()
        syncLink()
        onSync?()
    }

    /// PDFKit's own icon for a passage with a note (a private image view, which some systems never
    /// add) gives way to Lemma's, drawn in the same place, so there is never a second one. Its icon
    /// for a highlight with an empty note of another app's (no card, so no icon of Lemma's) stays.
    static let debugNoNativeIcons = ProcessInfo.processInfo.environment["LEMMA_DEBUG_NO_NATIVE_ICONS"] != nil
    func hideNativeIcons() {
        guard let reader else { return }
        let host = reader.pageLayer
        let mine = noteIcons.values.filter { !$0.isHidden }.map { host.convert($0.frame, to: nil).insetBy(dx: -4, dy: -4) }
        func walk(_ v: NSView) {
            for s in v.subviews {
                if s is NoteIconView || s is CardView { continue }
                if NSStringFromClass(type(of: s)).contains("CursorManagingImageView") {
                    let r = s.convert(s.bounds, to: nil)
                    let hide = CommentCards.debugNoNativeIcons || mine.contains { $0.intersects(r) }
                    if s.isHidden != hide { s.isHidden = hide }
                } else { walk(s) }
            }
        }
        walk(reader)
    }

    /// The selected comment's passage gets a connector to its card when the card has been
    /// moved away from it (no outline: the highlight itself shows the passage).
    private func syncLink() {
        guard let reader, let a = selected, let page = a.page, Comments.markupTypes.contains(a.type ?? ""),
              !reader.notesHidden else {
            linkView?.removeFromSuperview(); linkView = nil; return
        }
        let host = reader.pageLayer
        func toHost(_ r: CGRect) -> CGRect { host.convert(reader.convert(r, from: page), from: reader) }
        let passage = Comments.lineRects(of: a).map(toHost)
        let card = isOpen(a) && a !== editing ? toHost(cardRect(for: a, page: page)) : nil
        let frame = passage.reduce(card ?? passage[0]) { $0.union($1) }.insetBy(dx: -6, dy: -6).integral
        let v = linkView ?? { let v = PassageLinkView(); host.addSubview(v, positioned: .below, relativeTo: nil); linkView = v; return v }()
        if v.superview !== host { host.addSubview(v, positioned: .below, relativeTo: nil) }
        v.frame = frame
        let local = Coordinates.hostToLocal(frame: frame, hostFlipped: host.isFlipped)
        v.passage = passage.map { $0.applying(local) }
        v.card = card?.applying(local)
        v.needsDisplay = true
    }
}

/// A note's icon, for a sticky note and beside a marked passage: exactly PDFKit's note icon beside
/// a highlight with a note (the one Preview shows), drawn the way PDFKit draws it: the `text.bubble.fill` symbol in palette
/// rendering, dark rules on the note's colour, scaled into a 16 pt square.
final class NoteIconView: NSView {
    weak var annotation: PDFAnnotation?
    var color: NoteColor = .yellow { didSet { if color != oldValue { image.image = NoteIconView.icon(color) } } }
    private let image: NSImageView = CommentCards.debugTiming ? TimedImageView() : NSImageView()
    /// With LEMMA_DEBUG_ICONTIMING, logs when the icon is drawn.
    final class TimedImageView: NSImageView {
        override func draw(_ r: NSRect) { if CommentCards.debugTiming { print(String(format: "icon draw %.6f", CACurrentMediaTime())) }; super.draw(r) }
        override func updateLayer() { if CommentCards.debugTiming { print(String(format: "icon updateLayer %.6f", CACurrentMediaTime())) }; super.updateLayer() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.image = NoteIconView.icon(color)
        image.autoresizingMask = [.width, .height]
        image.frame = bounds
        addSubview(image)
    }
    required init?(coder: NSCoder) { fatalError() }

    private static var icons: [NoteColor: NSImage] = [:]
    static func icon(_ c: NoteColor) -> NSImage {
        if let i = icons[c] { return i }
        let config = NSImage.SymbolConfiguration(pointSize: 48, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(genericGamma22White: 0, alpha: 1), c.highlight]))
        let i = NSImage(systemSymbolName: "text.bubble.fill", accessibilityDescription: "Note")?.withSymbolConfiguration(config) ?? NSImage()
        icons[c] = i
        return i
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
}

/// One open comment's typeset card, drawn crisply at the current zoom.
final class CardView: NSView {
    let annotation: PDFAnnotation
    static let room: CGFloat = 6
    private var map: CGAffineTransform = .identity
    private var card: CGRect = .zero
    private var tail: CardTail?
    private var layout: NoteLayout?
    private var color: NoteColor = .yellow
    private var author: String?
    private var selected = false

    init(annotation: PDFAnnotation) {
        self.annotation = annotation
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOffset = CGSize(width: 0, height: -1.5)
        layer?.shadowRadius = 6
        layer?.shadowOpacity = 0.13
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    func update(frame target: CGRect, map: CGAffineTransform, card: CGRect, tail: CardTail?, layout: NoteLayout, color: NoteColor,
                author: String?, selected: Bool) {
        let changed = layout !== self.layout || color != self.color || author != self.author || selected != self.selected
            || card.size != self.card.size || tail != self.tail
            || map.a != self.map.a || map.b != self.map.b || map.c != self.map.c || map.d != self.map.d
        self.map = map; self.card = card; self.tail = tail; self.layout = layout; self.color = color; self.author = author
        self.selected = selected
        if target != frame { frame = target; needsDisplay = true }
        // Selected: lifted a touch further off the page, no outline.
        layer?.shadowOpacity = selected ? 0.24 : 0.13
        layer?.shadowRadius = selected ? 9 : 6
        if changed { needsDisplay = true }
    }

    /// A transform that scales the layer about a point given in the superview's coordinates.
    private func scale(_ s: CGFloat, about hostPoint: CGPoint) -> CATransform3D {
        guard let layer else { return CATransform3DIdentity }
        var q = convert(hostPoint, from: superview)
        if isFlipped != (layer.isGeometryFlipped) { q.y = bounds.height - q.y }
        // Relative to the layer's anchor point.
        let ax = layer.anchorPoint.x * bounds.width, ay = layer.anchorPoint.y * bounds.height
        let dx = q.x - ax, dy = q.y - ay
        var t = CATransform3DMakeTranslation(-dx, -dy, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(t, CATransform3DMakeTranslation(dx, dy, 0))
    }

    /// Opens out of the point where its note is (superview coordinates).
    /// The card is opaque almost at once, so its text never sits on top of the page's.
    func appear(from hostPoint: CGPoint) {
        guard let layer else { return }
        layer.removeAllAnimations()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1
        fade.duration = Glide.reduceMotion ? 0.14 : 0.05
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "fadeIn")
        guard !Glide.reduceMotion else { return }
        let grow = CASpringAnimation(keyPath: "transform")
        grow.fromValue = scale(0.3, about: hostPoint)
        grow.toValue = CATransform3DIdentity
        grow.mass = 1; grow.stiffness = 480; grow.damping = 34; grow.initialVelocity = 0
        grow.duration = grow.settlingDuration
        layer.add(grow, forKey: "grow")
    }

    /// Folds back into its note, staying opaque until it is small, then goes away.
    func disappear() {
        guard let layer else { removeFromSuperview(); return }
        let target = tail?.tip.applying(map) ?? CGPoint(x: card.minX, y: card.maxY).applying(map)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.removeFromSuperview() }
        // From wherever it is now (it may still be growing).
        let now = layer.presentation()
        let from = now?.transform ?? CATransform3DIdentity
        let alpha = now?.opacity ?? 1
        layer.removeAllAnimations()
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [alpha, alpha, 0]
        fade.keyTimes = Glide.reduceMotion ? [0, 0, 1] : [0, 0.55, 1]
        let shrink = CABasicAnimation(keyPath: "transform")
        shrink.fromValue = from
        shrink.toValue = Glide.reduceMotion ? CATransform3DIdentity : scale(0.15, about: target)
        shrink.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.9, 0.6)
        let group = CAAnimationGroup()
        group.animations = [fade, shrink]
        group.duration = Glide.reduceMotion ? 0.12 : 0.16
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        layer.add(group, forKey: "fold")
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let layout else { return }
        let toLocal = map.concatenating(Coordinates.hostToLocal(frame: frame, hostFlipped: superview?.isFlipped ?? false))
        ctx.saveGState()
        ctx.concatenate(toLocal)
        CardStyle.draw(layout: layout, color: color, author: author, in: ctx, rect: card, fontSize: Settings.fontSize, tail: tail)
        ctx.restoreGState()
    }
}

// MARK: - Editing

/// Writing a comment: the card turns into its LaTeX source, in place. Only the
/// source is shown while editing; it is typeset again when you finish.
final class CommentEditor: NSView, NSTextViewDelegate {
    let annotation: PDFAnnotation
    let textView = LaTeXTextView()
    private let scroll = NSScrollView()
    private var swatches: [NSButton] = []
    private var textHeight: NSLayoutConstraint!
    private let footer = NSStackView()
    private let privateUndo = UndoManager()

    var onCommit: ((String) -> Void)?
    var onRevert: (() -> Void)?
    var onFirstEdit: (() -> Void)?
    var onColor: ((NoteColor) -> Void)?
    var onResize: (() -> Void)?

    static let minWidth: CGFloat = 300

    init(annotation: PDFAnnotation, source: String, color: NoteColor) {
        self.annotation = annotation
        super.init(frame: NSRect(x: 0, y: 0, width: CommentEditor.minWidth, height: 100))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = CommentEditor.mono
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.drawsBackground = false
        textView.delegate = self
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = source
        textView.setAccessibilityLabel("LaTeX source")
        textView.onCommit = { [weak self] in self?.commit() }
        textView.onRevert = { [weak self] in self?.revert() }
        textView.onResign = { [weak self] in
            guard let self, let fr = self.window?.firstResponder else { return }
            if fr !== self.textView && (fr as? NSView)?.isDescendant(of: self) != true { self.commit() }
        }
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        // Overlay scrollers never take width from the text, so the text never reflows
        // just because a scroller appeared.
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let colors = NSStackView()
        colors.spacing = 2
        for c in NoteColor.allCases {
            let b = NSButton(image: Swatch.image(c, diameter: 12, framed: true), target: self, action: #selector(pick(_:)))
            b.isBordered = false
            b.refusesFirstResponder = true
            b.toolTip = c.title
            b.identifier = NSUserInterfaceItemIdentifier(c.rawValue)
            b.setAccessibilityLabel("\(c.title)")
            swatches.append(b)
            colors.addArrangedSubview(b)
        }
        let hint = NSTextField(labelWithString: "⌘↩")
        hint.font = .systemFont(ofSize: 11, weight: .medium)
        hint.textColor = .tertiaryLabelColor
        let done = NSButton(title: "Done", target: self, action: #selector(doneClicked))
        done.makeProminentDone()
        done.controlSize = .small
        done.refusesFirstResponder = true
        done.toolTip = "Finish (⌘↩ or Esc). ⌘. discards this edit."
        footer.setViews([colors, NSView(), hint, done], in: .leading)
        footer.spacing = 8
        footer.alignment = .centerY
        for v in [scroll, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        textHeight = scroll.heightAnchor.constraint(equalToConstant: 40)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textHeight,
            footer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            // The frame is set from preferredHeight; the chain never fights it mid-resize.
            footer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
        ])
        setColor(color)
        highlight()
        sizeText()
    }

    required init?(coder: NSCoder) { fatalError() }

    static let mono = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    private lazy var footerHeight: CGFloat = max(24, ceil(footer.fittingSize.height))
    var preferredHeight: CGFloat { textHeight.constant + 10 + 6 + footerHeight + 8 }

    func setColor(_ color: NoteColor) {
        for b in swatches {
            let c = NoteColor(rawValue: b.identifier?.rawValue ?? "") ?? .yellow
            b.image = Swatch.image(c, diameter: 12, selected: c == color, framed: true)
        }
    }

    @objc private func pick(_ sender: NSButton) {
        guard let c = NoteColor(rawValue: sender.identifier?.rawValue ?? "") else { return }
        setColor(c)
        onColor?(c)
    }

    @objc private func doneClicked() { commit() }

    private var committed = false
    func commit() {
        guard !committed else { return }
        committed = true
        onCommit?(textView.string)
    }

    /// Discards this round (⌘.); the editor is finished either way.
    func revert() {
        guard !committed else { return }
        committed = true
        onRevert?()
    }

    func focus() {
        window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    func undoManager(for view: NSTextView) -> UndoManager? { privateUndo }

    private var edited = false
    func textDidChange(_ notification: Notification) {
        if !edited { edited = true; onFirstEdit?() }
        highlight()
        if sizeText() { onResize?() }
    }

    /// A wider or narrower editor wraps the source differently: measure again, after this layout pass.
    private var measuredWidth: CGFloat = 0
    override func layout() {
        super.layout()
        let w = scroll.contentSize.width
        guard abs(w - measuredWidth) > 0.5 else { return }
        measuredWidth = w
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sizeText() else { return }
            self.onResize?()
        }
    }

    @discardableResult
    private func sizeText() -> Bool {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return false }
        lm.ensureLayout(for: tc)
        let h = min(max(lm.usedRect(for: tc).height + 6, 36), 260)
        guard abs(h - textHeight.constant) > 0.5 else { return false }
        textHeight.constant = h
        return true
    }

    /// Quiet syntax colouring: math reads as normal text, its delimiters in the rubric,
    /// commands in a muted ink, comments faint.
    private func highlight() {
        guard let storage = textView.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        let s = storage.string
        storage.beginEditing()
        storage.setAttributes([.font: CommentEditor.mono, .foregroundColor: NSColor.labelColor], range: full)
        if let re = try? NSRegularExpression(pattern: "\\\\[A-Za-z@]+\\*?") {
            for m in re.matches(in: s, range: full) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: m.range)
            }
        }
        let delims = "(?<!\\\\)\\$\\$?|\\\\[\\[\\]()]|\\\\(?:begin|end)\\{(?:equation|align|gather|multline|CD)\\*?\\}"
        if let re = try? NSRegularExpression(pattern: delims) {
            for m in re.matches(in: s, range: full) {
                storage.addAttribute(.foregroundColor, value: Palette.rubricUI, range: m.range)
            }
        }
        if let re = try? NSRegularExpression(pattern: "(?<!\\\\)%.*$", options: [.anchorsMatchLines]) {
            for m in re.matches(in: s, range: full) {
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: m.range)
            }
        }
        storage.endEditing()
        textView.typingAttributes = [.font: CommentEditor.mono, .foregroundColor: NSColor.labelColor]
    }
}

// MARK: - Other apps' text boxes, and the passage outline

/// A text box written in another app (Preview, Acrobat…) whose text contains
/// LaTeX, shown typeset over PDFKit's plain rendering. The file is untouched.
final class ForeignTextView: NSView {
    let annotation: PDFAnnotation
    private var map: CGAffineTransform = .identity
    private var layout: NoteLayout?
    private var laidOut: (String, String, CGFloat)?

    static func hasMath(_ s: String?) -> Bool {
        guard let s else { return false }
        return s.contains("$") || s.contains("\\(") || s.contains("\\[") || s.contains("\\begin{")
    }

    init(annotation: PDFAnnotation) {
        self.annotation = annotation
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var fontSize: CGFloat { max(6, annotation.font?.pointSize ?? 12) }

    func update(frame target: CGRect, map: CGAffineTransform, preamble: String) {
        let text = annotation.contents ?? ""
        let width = annotation.bounds.width - 6
        if laidOut.map({ $0 != (text, preamble, width) }) ?? true {
            layout = NoteLayout(source: text, preamble: preamble, fontSize: fontSize, maxWidth: max(20, width))
            laidOut = (text, preamble, width)
            needsDisplay = true
        }
        if target != frame { frame = target }
        if map.a != self.map.a || map.b != self.map.b || map.c != self.map.c || map.d != self.map.d { needsDisplay = true }
        self.map = map
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let layout else { return }
        ctx.saveGState()
        ctx.concatenate(map.concatenating(Coordinates.hostToLocal(frame: frame, hostFlipped: superview?.isFlipped ?? false)))
        let b = annotation.bounds
        ctx.clip(to: b)
        let bg = (annotation.color.alphaComponent > 0.05 ? annotation.color : NSColor.white).cgColor
        ctx.setFillColor(bg)
        ctx.fill(b)
        let ink = (annotation.fontColor ?? .black).cgColor
        layout.draw(in: ctx, topLeft: CGPoint(x: b.minX + 3, y: b.maxY - 2), ink: ink)
        ctx.restoreGState()
    }
}

/// A quiet dashed connector from a selected passage to its card, when the card has been moved away.
final class PassageLinkView: NSView {
    var passage: [CGRect] = []
    var card: CGRect?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let first = passage.first else { return }
        guard let card else { return }
        let union = passage.dropFirst().reduce(first) { $0.union($1) }
        let a = CGPoint(x: min(max(card.midX, union.minX), union.maxX), y: min(max(card.midY, union.minY), union.maxY))
        let b = CGPoint(x: min(max(a.x, card.minX), card.maxX), y: min(max(a.y, card.minY), card.maxY))
        if hypot(a.x - b.x, a.y - b.y) > 28 {
            ctx.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: a); ctx.addLine(to: b)
            ctx.strokePath()
        }
    }
}

enum Coordinates {
    /// From a superview's coordinates to an unflipped view's own, given the view's frame.
    static func hostToLocal(frame: CGRect, hostFlipped: Bool) -> CGAffineTransform {
        hostFlipped
            ? CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -frame.minX, ty: frame.maxY)
            : CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
    }
}
