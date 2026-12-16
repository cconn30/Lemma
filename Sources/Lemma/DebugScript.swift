import AppKit
import PDFKit
import QuartzCore

/// LEMMA_SELFTEST=<dir>: drives the UI through a scripted session and writes
/// window snapshots there. Development aid only.
enum SelfTest {
    private static var activity: NSObjectProtocol?
    static func startIfRequested() {
        // LEMMA_SHOW_REFERENCES=1: View ▸ Detected References opened, once, for each window as it opens.
        if ProcessInfo.processInfo.environment["LEMMA_SHOW_REFERENCES"] != nil {
            var done = Set<ObjectIdentifier>()
            func turnOn() {
                for w in NSApp.windows {
                    guard let wc = w.windowController as? DocumentWindowController, done.insert(ObjectIdentifier(wc)).inserted else { continue }
                    wc.reader.showReferenceList()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: turnOn)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: turnOn)
        }
        // LEMMA_WINDOW_TEST=<pdf>:<pdf>:…: opens each in turn and reports where its window went, then
        // closes them all and opens the first again (its window should come back where it was).
        if let list = ProcessInfo.processInfo.environment["LEMMA_WINDOW_TEST"] {
            setvbuf(stdout, nil, _IOLBF, 0)
            let files = list.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
            func frames() -> String {
                NSApp.orderedWindows.compactMap { w in (w.windowController as? DocumentWindowController).map { _ in "\(w.title) \(NSStringFromRect(w.frame))" } }.joined(separator: " | ")
            }
            var t = 1.0
            for f in files {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    NSDocumentController.shared.openDocument(withContentsOf: f, display: true) { _, _, _ in print("window test: opened \(f.lastPathComponent): \(frames())") }
                }
                t += 1.2
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                if let w = NSApp.orderedWindows.first(where: { $0.windowController is DocumentWindowController }) {
                    w.setFrame(NSRect(x: 140, y: 120, width: 700, height: 640), display: true)
                    print("window test: resized front to \(NSStringFromRect(w.frame))")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.8) {
                for d in NSDocumentController.shared.documents { d.close() }
                print("window test: closed all")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + t + 1.6) {
                for f in [files.last!, files.first!] {
                    NSDocumentController.shared.openDocument(withContentsOf: f, display: true) { _, _, _ in print("window test: reopened \(f.lastPathComponent): \(frames())") }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + t + 4) { exit(0) }
            return
        }
        // LEMMA_PLACES_TEST=<pdf>: remembers three places, opens Recent Places as a menu, moves the
        // highlight down with the arrow key and reports the preview beside it.
        if let path = ProcessInfo.processInfo.environment["LEMMA_PLACES_TEST"] {
            setvbuf(stdout, nil, _IOLBF, 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { _, _, _ in }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                guard let wc = NSApp.orderedWindows.compactMap({ $0.windowController as? DocumentWindowController }).first,
                      let doc = wc.reader.document else { print("places test: no window"); exit(1) }
                for i in [0, min(4, doc.pageCount - 1), min(8, doc.pageCount - 1)] {
                    wc.reader.go(to: doc.page(at: i)!)
                    wc.trail.markHere()
                }
                wc.reader.go(to: doc.page(at: doc.pageCount - 1)!)
                print("places test: \(wc.trail.back.count) places")
                let menu = NSMenu(title: "Recent Places")
                menu.delegate = RecentPlacesMenu.shared
                RecentPlacesMenu.shared.menuNeedsUpdate(menu)
                // A menu cannot open while another app is in front, so the highlight is sent directly.
                guard menu.items.count > 1 else { print("places test: too few items"); exit(1) }
                RecentPlacesMenu.shared.menu(menu, willHighlight: menu.items[1])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let panels = NSApp.windows.filter { $0 is NSPanel && $0.isVisible && $0.level.rawValue > NSWindow.Level.popUpMenu.rawValue }
                    print("places test: item \"\(menu.items[1].title)\"; preview shown \(!panels.isEmpty) \(panels.map { NSStringFromRect($0.frame) }) window \(panels.first?.windowNumber ?? 0)")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        RecentPlacesMenu.shared.menu(menu, willHighlight: nil)
                        print("places test: after leaving the item, preview shown \(NSApp.windows.contains { $0 is NSPanel && $0.isVisible && $0.level.rawValue > NSWindow.Level.popUpMenu.rawValue })")
                        exit(0)
                    }
                }
            }
            return
        }
        guard let dir = ProcessInfo.processInfo.environment["LEMMA_SELFTEST"] else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        // Keep timers honest while running in the background (no App Nap).
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "self-test")
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // LEMMA_SELFTEST_OPENONLY: open the file as a reader does (none of the steps below, which
        // group undo), report whether it counts as edited, and quit the ordinary way (a changed
        // document would be saved then).
        if ProcessInfo.processInfo.environment["LEMMA_SELFTEST_OPENONLY"] != nil,
           let f = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_FILE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                for d in NSDocumentController.shared.documents { d.close() }
                NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: f), display: true) { _, _, _ in }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                print("open only: edited", NSDocumentController.shared.documents.map(\.isDocumentEdited))
                NSApp.terminate(nil)
            }
            return
        }
        var steps: [(Double, () -> Void)] = []
        func wc() -> DocumentWindowController? {
            let wanted = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_FILE"].map { URL(fileURLWithPath: $0).standardizedFileURL }
            return NSDocumentController.shared.documents.first { $0.fileURL?.standardizedFileURL == wanted }?.windowControllers.first as? DocumentWindowController
        }
        /// Real actions arrive as separate events, each closing its undo group; steps here run from
        /// timers, so close the group the previous step opened by hand.
        /// Steps run from timers, not events, so undo groups are explicit: every step is one group,
        /// and `undoLast` closes the current step's group before undoing the previous one.
        func um() -> UndoManager? { (wc()?.document as? NSDocument)?.undoManager }
        func undoLast() {
            guard let um = um() else { return }
            while um.groupingLevel > 0 { um.endUndoGrouping() }
            while um.canUndo && um.undoActionName.isEmpty { um.undo() }   // empty groups from steps that only looked
            um.undo()                                                     // the action we mean
            um.beginUndoGrouping()
        }
        let real = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_REAL"] != nil
        func snap(_ name: String) {
            // On a real screen the shell captures the window itself when it sees this line.
            if real { print("snap", name); return }
            for (i, w) in NSApp.windows.enumerated() where w.isVisible {
                guard let view = w.contentView?.superview ?? w.contentView else { continue }
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                // PDFView draws through tiled layers that cacheDisplay misses; paint pages ourselves.
                if let wc = w.windowController as? DocumentWindowController, let doc = wc.reader.document {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                    let reader = wc.reader
                    let rInView = reader.convert(reader.bounds, to: view)
                    let flip = view.isFlipped
                    let ctx = NSGraphicsContext.current!.cgContext
                    let readerRect = flip ? CGRect(x: rInView.minX, y: view.bounds.height - rInView.maxY, width: rInView.width, height: rInView.height) : rInView
                    ctx.clip(to: readerRect)
                    ctx.setFillColor(NSColor(srgbRed: 0.918, green: 0.910, blue: 0.894, alpha: 1).cgColor)
                    ctx.fill(readerRect)
                    for i in 0..<doc.pageCount {
                        guard let page = doc.page(at: i) else { continue }
                        let pb = page.bounds(for: reader.displayBox)
                        let inReader = reader.convert(pb, from: page)
                        guard inReader.intersects(reader.bounds) else { continue }
                        var r = reader.convert(inReader, to: view)
                        if flip { r = CGRect(x: r.minX, y: view.bounds.height - r.maxY, width: r.width, height: r.height) }
                        ctx.saveGState()
                        ctx.translateBy(x: r.minX, y: r.minY)
                        ctx.scaleBy(x: r.width / pb.width, y: r.height / pb.height)
                        ctx.translateBy(x: -pb.minX, y: -pb.minY)
                        page.draw(with: reader.displayBox, to: ctx)
                        ctx.restoreGState()
                    }
                    ctx.resetClip()
                    // Floating views over the page (editing card, glass slip, peeks).
                    for sub in reader.overlayParent.subviews.filter({ !($0 is NSScrollView) }) + reader.pageLayer.subviews.filter({ $0 is CardView || $0 is PassageLinkView || $0 is ForeignTextView })
                        where !sub.isHidden && sub.alphaValue > 0.01 {
                        guard let srep = sub.bitmapImageRepForCachingDisplay(in: sub.bounds) else { continue }
                        sub.cacheDisplay(in: sub.bounds, to: srep)
                        var r = sub.convert(sub.bounds, to: view)
                        if flip { r = CGRect(x: r.minX, y: view.bounds.height - r.maxY, width: r.width, height: r.height) }
                        if sub is GlassHint {
                            let path = CGPath(roundedRect: r, cornerWidth: 16, cornerHeight: 16, transform: nil)
                            ctx.addPath(path); ctx.setFillColor(NSColor(white: 0.97, alpha: 0.92).cgColor); ctx.fillPath()
                        }
                        srep.draw(in: r)
                    }
                    // The toolbar floats above the pages.
                    let barH = w.frame.height - w.contentLayoutRect.height
                    if let base = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: base)
                        let strip = CGRect(x: 0, y: view.bounds.height - barH, width: view.bounds.width, height: barH)
                        if let cg = base.cgImage, let crop = cg.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: barH * CGFloat(cg.height) / view.bounds.height)) {
                            ctx.draw(crop, in: strip)
                        }
                    }
                    NSGraphicsContext.restoreGraphicsState()
                }
                let tag = w is NSPanel ? "panel" : (w.className.contains("Popover") ? "popover" : "win\(i)")
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: out.appendingPathComponent("\(name)-\(tag).png"))
            }
            print("snap", name)
        }
        steps.append((0.6, {
            NSApp.activate()
            print("documents at start:", NSDocumentController.shared.documents.map { $0.fileURL?.lastPathComponent ?? "?" })
            NSApp.windows.filter { $0 is NSPanel }.forEach { $0.close() }
            // Only ever touch the file we were given; close anything restored from a previous session.
            let wanted = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_FILE"].map { URL(fileURLWithPath: $0).standardizedFileURL }
            for d in NSDocumentController.shared.documents where d.fileURL?.standardizedFileURL != wanted { d.close() }
            if NSDocumentController.shared.documents.isEmpty, let f = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_FILE"] {
                NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: f), display: true) { d, _, e in
                    print("opened", d as Any, e as Any)
                }
            }
        }))
        func comments() -> [PDFAnnotation] { Comments.all(in: wc()?.reader.document).map { $0.0 } }
        steps.append((2.0, { snap("01-open") }))
        let openSteps = steps.count
        steps.append((0.5, {
            guard let wc = wc(), let doc = wc.reader.document else { return }
            let sel = doc.findString("admissible", withOptions: .caseInsensitive).first
            wc.reader.setCurrentSelection(sel, animate: false)
            wc.addComment(nil)
        }))
        steps.append((0.8, {
            wc()?.debugType("""
            Admissible means: no prime $p$ has $\\{h_i \\bmod p\\}$ covering all of $\\Z/p\\Z$.
            \\[ \\#\\{h \\bmod p\\} < p \\quad\\text{for all } p. \\]
            """)
        }))
        steps.append((0.6, {
            let cards = wc()?.reader.pageLayer.subviews.filter { $0 is CardView && $0.alphaValue > 0.01 }.count ?? -1
            print("editing: editor open \(wc()?.debugEditing != nil); typeset cards visible while editing: \(cards)")
            snap("02-editing")
        }))
        steps.append((0.3, { wc()?.commitEditing() }))
        steps.append((0.6, {
            let c = comments()
            print("after commit: \(c.count) comments, types \(c.map { $0.type ?? "?" }), quads \(c.map { Comments.lineRects(of: $0).count }), open \(c.map { wc()?.isOpen($0) ?? false })")
            snap("03-note")
        }))
        steps.append((0.3, { wc()?.showComments(nil) }))
        steps.append((0.8, { snap("04-sidebar") }))
        steps.append((0.3, {
            guard let wc = wc(), let doc = wc.reader.document, let page = doc.page(at: 0) else { return }
            wc.reader(wc.reader, placeCommentAt: CGPoint(x: 330, y: 260), on: page)
        }))
        steps.append((0.6, {
            wc()?.debugType("""
            \\begin{CD} A @>f>> B \\\\ @VgVV @VVhV \\\\ C @>k>> D \\end{CD}
            so $h\\circ f = k\\circ g$. Also \\textbf{bold}, \\emph{emph}, and an error $\\foo$.
            """)
        }))
        steps.append((0.6, { snap("05-second") }))
        steps.append((0.3, { wc()?.commitEditing() }))
        // A new note that is left empty disappears again.
        steps.append((0.3, {
            guard let wc = wc(), let page = wc.reader.document?.page(at: 0) else { return }
            let before = comments().count
            wc.reader(wc.reader, placeCommentAt: CGPoint(x: 100, y: 120), on: page)
            wc.commitEditing()
            print("empty new note discarded: \(comments().count == before)")
        }))
        // A bare highlight given a note afterwards ("Add Note to Highlight") shows the note icon.
        var bare: PDFAnnotation?
        func nativeIcons(_ v: NSView) -> [NSView] {
            // The note icons on screen: Lemma's, and any of PDFKit's still showing.
            v.subviews.flatMap { s in (s is NoteIconView || NSStringFromClass(type(of: s)).contains("CursorManagingImageView")) && !s.isHidden ? [s] : nativeIcons(s) }
        }
        steps.append((0.3, {
            guard let wc = wc(), let page = wc.reader.document?.page(at: 0),
                  let sel = wc.reader.document?.findString("shows that the", withOptions: []).first else { print("bare highlight: no text"); return }
            wc.reader.setCurrentSelection(sel, animate: false)
            wc.highlightSelection(nil)
            bare = page.annotations.last { $0.type == "Highlight" && ($0.contents ?? "").isEmpty }
            print("bare highlight made: \(bare != nil), icons now \(nativeIcons(wc.reader).count)")
            // Right-click on it: Lemma's items only, none of PDFKit's (its note is a popup Lemma doesn't show).
            guard let h = bare, let line = Comments.lineRects(of: h).first, let win = wc.window else { return }
            let at = wc.reader.convert(wc.reader.convert(CGPoint(x: line.midX, y: line.midY), from: page), to: nil)
            if let ev = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: 0,
                                           windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
               let menu = wc.reader.menu(for: ev) {
                let titles = menu.items.map(\.title)
                let pdfkit = menu.items.filter { PDFContextMenu.isAnnotationItem($0) || PDFContextMenu.isStylePicker($0) }.count
                print("highlight menu: Lemma's note item \(titles.contains("Add Note to Highlight")), PDFKit annotation items \(pdfkit), \"Remove Highlight\" \(titles.filter { $0 == "Remove Highlight" }.count)x, colour \(titles.contains("Color")), sticky item \(titles.contains("Add Note Here"))")
            }
            wc.reader.select(nil)
        }))
        steps.append((0.4, {
            guard let wc = wc(), let h = bare else { return }
            wc.beginEditing(h, isNew: false)
            wc.debugType("A note added to an existing highlight.")
        }))
        steps.append((0.3, { wc()?.commitEditing() }))
        steps.append((0.6, {
            guard let wc = wc(), let h = bare, let page = h.page else { return }
            let want = wc.reader.convert(wc.reader.convert(Comments.passageIcon(h), from: page), to: nil)
            let icons = nativeIcons(wc.reader).map { $0.convert($0.bounds, to: nil) }
            print("note added to bare highlight: contents set \(!(h.contents ?? "").isEmpty), icon at its place \(icons.contains { $0.insetBy(dx: -4, dy: -4).intersects(want) }) (icons \(icons.count))")
            snap("05b-note-on-highlight")
        }))
        steps.append((0.2, {
            guard let wc = wc(), let h = bare, let page = h.page else { return }
            page.removeAnnotation(h); wc.reader.cards.sync()
        }))
        // Editing safety: typing marks the document edited; a save mid-edit then ⌘. restores the note.
        steps.append((0.3, {
            guard let wc = wc(), let doc = wc.document as? NSDocument,
                  let first = comments().first(where: { $0.type == "Highlight" }) else { return }
            let original = first.contents
            doc.updateChangeCount(.changeCleared)
            wc.beginEditing(first, isNew: false)
            wc.debugType("DRAFT that will be discarded")
            print("typing marks document edited: \(doc.isDocumentEdited)")
            wc.flushEditing()   // what a save or autosave does mid-edit
            wc.debugRevert()
            print("after save + ⌘.: note restored \(first.contents == original); document edited (so the file is rewritten) \(doc.isDocumentEdited)")
        }))
        steps.append((0.3, {
            guard let wc = wc(), let page = wc.reader.document?.page(at: 0), let um = um() else { return }
            let before = comments().count
            wc.reader(wc.reader, placeCommentAt: CGPoint(x: 120, y: 150), on: page)
            wc.debugType("about to delete")
            let undoName = um.undoActionName
            wc.deleteSelectedComment(nil)
            print("deleting a note still being written: gone \(comments().count == before); new undo step: \(um.undoActionName != undoName ? um.undoActionName : "none")")
        }))
        // Folded by default; clicking opens.
        steps.append((0.4, {
            guard let wc = wc() else { return }
            wc.closeAll(nil)
            print("after close all, open:", comments().map { wc.isOpen($0) })
        }))
        steps.append((0.6, { snap("05b-folded") }))
        steps.append((0.3, {
            guard let wc = wc(), let first = comments().first, let page = first.page else { return }
            // Click the note's bubble.
            let r = wc.reader.cards.iconRect(for: first) ?? .zero
            let p = CGPoint(x: r.midX, y: r.midY)
            let icon = wc.reader.commentIcon(at: p, on: page)
            print("bubble hit at top line end: \(icon === first)")
            wc.reader(wc.reader, toggle: first)
            print("after click, open: \(wc.isOpen(first))")
        }))
        steps.append((0.6, { snap("05c-one-open") }))
        steps.append((0.2, {
            guard let wc = wc() else { return }
            wc.reader.select(nil)
            let c = comments()
            func i() -> Int { c.firstIndex { $0 === wc.reader.selectedComment } ?? -1 }
            wc.nextComment(nil); let a = i()
            wc.nextComment(nil); let b = i()
            wc.previousComment(nil); let d = i()
            print("next/next/prev indexes:", a, b, d)
        }))
        // Macros that belong to this paper.
        steps.append((0.2, {
            guard let wc = wc(), let doc = wc.reader.document else { return }
            wc.debugSetPaperMacros("\\newcommand{\\Hcal}{\\mathcal{H}}")
            let l = NoteLayout(source: "Paper macro: $\\Hcal = \\{h_1,\\dots,h_k\\}$", preamble: Settings.preamble(for: doc),
                               fontSize: Settings.fontSize, maxWidth: Settings.maxWidth)
            print("paper macro typesets without errors:", l.errors.isEmpty, l.errors)
        }))
        // A sticky note written in another reader, with math in it.
        var foreign: PDFAnnotation?
        steps.append((0.3, {
            guard let wc = wc(), let page = wc.reader.document?.page(at: 0) else { return }
            let a = PDFAnnotation(bounds: CGRect(x: 520, y: 520, width: 20, height: 20), forType: .text, withProperties: nil)
            a.contents = "Is $k \\ge 105$ optimal? Maynard gets $k=50$ with $\\sum_{i} t_i \\le 1$."
            a.userName = "A. Colleague"
            page.addAnnotation(a)
            // As if read from the file: shown at Lemma's icon size.
            if let doc = wc.reader.document { Comments.fitStickies(in: doc) }
            foreign = a
            NotificationCenter.default.post(name: .lemmaNotesChanged, object: nil)
            wc.setOpen(a, true)
            print("foreign is a comment:", Comments.isComment(a), "mine:", Comments.isMine(a))
        }))
        steps.append((0.6, { snap("05d-foreign") }))
        steps.append((0.3, {
            guard let wc = wc() else { return }
            let (shown, n) = wc.debugSearch("prime")
            print("search 'prime': results sidebar shown \(shown), \(n) matches")
        }))
        steps.append((0.8, { snap("05e-search") }))
        steps.append((0.2, {
            guard let wc = wc() else { return }
            let (shown, _) = wc.debugSearch("")
            print("search cleared: results sidebar shown \(shown)")
        }))
        steps.append((0.8, { snap("05f-search-closed") }))
        // Color binds highlight and card.
        steps.append((0.2, {
            guard let wc = wc(), let first = comments().first else { return }
            print("color before: \(Comments.color(first).rawValue)")
            wc.debugSetColor(.blue, of: first)
            print("color now: \(Comments.color(first).rawValue)")
            undoLast()
            print("after undo color: \(Comments.color(first).rawValue)")
            _ = foreign
        }))
        steps.append((0.2, {
            guard let wc = wc() else { return }
            if let copy = wc.readingCopyData(), let back = PDFDocument(data: copy) {
                try? copy.write(to: out.appendingPathComponent("reading-copy.pdf"))
                let all = (0..<back.pageCount).flatMap { back.page(at: $0)!.annotations }
                let stamps = all.filter { $0.type == "Stamp" }
                let bubbles = all.filter { Comments.markupTypes.contains($0.type ?? "") && !($0.contents ?? "").isEmpty }
                print("reading copy: \(stamps.count) cards, highlights still carrying text: \(bubbles.count), live comments: \(comments().count)")
            }
        }))
        steps.append((0.5, {
            guard let d = wc()?.document as? NSDocument else { return }
            d.save(to: out.appendingPathComponent("saved.pdf"), ofType: "com.adobe.pdf", for: .saveToOperation) { err in
                print("saved", err as Any)
            }
        }))
        // Drag an open card.
        var dragged: PDFAnnotation?
        steps.append((0.5, {
            guard let wc = wc(), let w = wc.window, let n = comments().first(where: { wc.isOpen($0) && $0.type == "Highlight" }),
                  let page = n.page else { print("no open card to drag"); return }
            dragged = n
            let before = Comments.cardTopLeft(n)
            let r = wc.reader.cards.cardRect(for: n, page: page)
            let c = wc.reader.convert(wc.reader.convert(CGPoint(x: r.midX, y: r.midY), from: page), to: nil)
            func ev(_ t: NSEvent.EventType, _ p: CGPoint, _ clicks: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            }
            for k in 1...5 { NSApp.postEvent(ev(.leftMouseDragged, CGPoint(x: c.x - CGFloat(k * 8), y: c.y - CGFloat(k * 6))), atStart: false) }
            NSApp.postEvent(ev(.leftMouseUp, CGPoint(x: c.x - 40, y: c.y - 30)), atStart: false)
            wc.reader.mouseDown(with: ev(.leftMouseDown, c))
            print("drag: card from \(before as Any) to \(Comments.cardTopLeft(n) as Any); selected=\(wc.reader.selectedComment === n)")
        }))
        steps.append((0.5, { snap("06-dragged") }))
        steps.append((0.4, {
            guard let wc = wc(), let n = dragged else { return }
            undoLast()
            print("undo move -> \(Comments.cardTopLeft(n) as Any)")
            let del = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: wc.window!.windowNumber, context: nil, characters: "\u{7f}",
                                       charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
            wc.window?.makeFirstResponder(wc.reader)
            wc.reader.select(n)
            wc.reader.keyDown(with: del)
            print("after delete, note on page: \(n.page != nil)")
            undoLast()
            print("after undo delete, note on page: \(n.page != nil)")
        }))
        steps.append((0.4, {
            guard let wc = wc(), let w = wc.window, let n = dragged, let page = n.page else { return }
            if !wc.isOpen(n) { wc.setOpen(n, true) }
            let r = wc.reader.cards.cardRect(for: n, page: page)
            let c = wc.reader.convert(wc.reader.convert(CGPoint(x: r.midX, y: r.midY), from: page), to: nil)
            let e = NSEvent.mouseEvent(with: .leftMouseDown, location: c, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
            wc.reader.mouseDown(with: e)
        }))
        steps.append((0.8, {
            print("double-click opened editor: \(wc()?.debugEditing != nil)")
            snap("07-reedit")
            wc()?.commitEditing()
        }))
        // Real clicks (mouse down, with the mouse up already queued, as a person clicks).
        func click(_ wc: DocumentWindowController, _ p: CGPoint, on page: PDFPage) {
            guard let w = wc.window else { return }
            let c = wc.reader.convert(wc.reader.convert(p, from: page), to: nil)
            func ev(_ t: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: c, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(ev(.leftMouseUp), atStart: false)
            wc.reader.mouseDown(with: ev(.leftMouseDown))
        }
        steps.append((0.4, {
            guard let wc = wc(), let hl = comments().first(where: { $0.type == "Highlight" }), let page = hl.page,
                  let mark = wc.reader.cards.iconRect(for: hl) else { print("click test: no highlight"); return }
            wc.closeAll(nil)
            click(wc, CGPoint(x: mark.midX, y: mark.midY), on: page)
            print("click note icon -> open \(wc.isOpen(hl))")
            let line = Comments.lineRects(of: hl)[0]
            click(wc, CGPoint(x: line.midX, y: line.midY), on: page)
            print("click passage -> open \(wc.isOpen(hl)); text selected: \"\(wc.reader.currentSelection?.string ?? "")\"")
            click(wc, CGPoint(x: line.midX, y: line.midY), on: page)
            print("click passage again -> open \(wc.isOpen(hl))")
            if let st = comments().first(where: { $0.type == "Text" }), let sp = st.page {
                let before = sp.annotations.count
                let icon = Comments.stickyIcon(st)
                click(wc, CGPoint(x: icon.midX, y: icon.midY), on: sp)
                print("click sticky icon -> open \(wc.isOpen(st)); annotations added by PDFKit: \(sp.annotations.count - before)")
            }
        }))
        // Real clicks on the note icon on screen (Lemma's, or PDFKit's where it still shows), posted to the window (through hit-testing).
        func iconViews(_ wc: DocumentWindowController) -> [NSView] {
            var icons: [NSView] = []
            func walk(_ v: NSView) {
                for s in v.subviews {
                    if (s is NoteIconView || NSStringFromClass(type(of: s)).contains("CursorManagingImageView")) && !s.isHidden { icons.append(s) }
                    walk(s)
                }
            }
            walk(wc.reader)
            return icons
        }
        func post(_ wc: DocumentWindowController, at c: CGPoint, count: Int) {
            guard let w = wc.window else { return }
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: t, location: c, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!, atStart: false)
            }
        }
        /// The icon view of the first commented highlight (the one nearest where its icon belongs).
        func highlightIcon(_ wc: DocumentWindowController) -> NSView? {
            guard let hl = comments().first(where: { $0.type == "Highlight" }), let page = hl.page,
                  let est = wc.reader.cards.iconRect(for: hl) else { return nil }
            let e = wc.reader.convert(wc.reader.convert(est, from: page), to: nil)
            func d(_ v: NSView) -> CGFloat { let r = v.convert(v.bounds, to: nil); return hypot(r.midX - e.midX, r.midY - e.midY) }
            return iconViews(wc).filter { d($0) < 12 }.min { d($0) < d($1) }
        }
        func iconCenter(_ wc: DocumentWindowController) -> CGPoint? {
            guard let icon = highlightIcon(wc) else { return nil }
            return icon.convert(CGPoint(x: icon.bounds.midX, y: icon.bounds.midY), to: nil)
        }
        var history: [Bool] = []
        var extraUnder: PDFAnnotation?
        _ = extraUnder
        steps.append((0.4, {
            guard let wc = wc(), let hl = comments().first(where: { $0.type == "Highlight" }), let page = hl.page else { return }
            wc.closeAll(nil)
            let icons = iconViews(wc)
            print("note icon views on screen: \(icons.count)")
            if let icon = highlightIcon(wc), let est = wc.reader.cards.iconRect(for: hl) {
                let r = wc.reader.convert(wc.reader.convert(icon.convert(icon.bounds, to: nil), from: nil), to: page)
                print(String(format: "icon view in page space %.1f,%.1f %.1fx%.1f; estimated %.1f,%.1f %.1fx%.1f",
                             r.minX, r.minY, r.width, r.height, est.minX, est.minY, est.width, est.height))
            }
            history = [wc.isOpen(hl)]
        }))
        // Six single clicks, each found afresh (opening may re-add the note and its icon view),
        // each checked only after the window has handled it.
        func clickRound(_ i: Int) {
            guard let wc = wc(), let c = iconCenter(wc) else { print("click \(i): no icon view"); return }
            post(wc, at: c, count: 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let hl = comments().first(where: { $0.type == "Highlight" }) else { return }
                history.append(wc.isOpen(hl))
                if i < 5 { clickRound(i + 1) } else {
                    let alternates = zip(history, history.dropFirst()).allSatisfy { $0 != $1 }
                    print("six real icon clicks alternate: \(alternates) \(history.map { $0 ? "o" : "c" }.joined())")
                }
            }
        }
        steps.append((0.3, { clickRound(0) }))
        steps.append((2.6, { snap("07a-icon-clicked") }))
        // A fast double and triple click: each click toggles, and no editor opens.
        steps.append((0.3, {
            guard let wc = wc(), let hl = comments().first(where: { $0.type == "Highlight" }), let c = iconCenter(wc) else { return }
            history = [wc.isOpen(hl)]
            post(wc, at: c, count: 1); post(wc, at: c, count: 2)
        }))
        steps.append((0.4, {
            guard let wc = wc(), let hl = comments().first(where: { $0.type == "Highlight" }), let c = iconCenter(wc) else { return }
            print("double click on icon: open \(history[0]) -> \(wc.isOpen(hl)), editor \(wc.debugEditing != nil)")
            history = [wc.isOpen(hl)]
            post(wc, at: c, count: 1); post(wc, at: c, count: 2); post(wc, at: c, count: 3)
        }))
        steps.append((0.4, {
            guard let wc = wc(), let hl = comments().first(where: { $0.type == "Highlight" }) else { return }
            print("triple click on icon: open \(history[0]) -> \(wc.isOpen(hl)), editor \(wc.debugEditing != nil)")
        }))
        // Hovering over the icon (hit-testing) and then clicking blank paper folds the note (and toggles nothing else).
        steps.append((0.3, {
            guard let wc = wc(), let w = wc.window, let hl = comments().first(where: { $0.type == "Highlight" }),
                  let c = iconCenter(wc), let page = hl.page else { return }
            _ = w.contentView?.hitTest(w.contentView!.convert(c, from: nil))
            if !wc.isOpen(hl) { wc.setOpen(hl, true) }
            history = [wc.isOpen(hl)]
            // A point in a margin that the window really delivers to the page, with no text or note there.
            let box = page.bounds(for: .cropBox)
            let mid = wc.reader.convert(CGPoint(x: wc.reader.bounds.midX, y: wc.reader.clearRect.midY), to: page)
            var blank: CGPoint?, blankOnPage: CGPoint?
            search: for x in [box.maxX - 14, box.minX + 14, box.maxX - 30, box.minX + 30] {
                for dy in stride(from: CGFloat(0), through: 200, by: 20) {
                    for y in [mid.y + dy, mid.y - dy] {
                        let pp = CGPoint(x: x, y: y)
                        let wp = wc.reader.convert(wc.reader.convert(pp, from: page), to: nil)
                        guard let hit = w.contentView?.hitTest(w.contentView!.convert(wp, from: nil)),
                              hit === wc.reader || hit.isDescendant(of: wc.reader),
                              wc.reader.page(for: wc.reader.convert(wp, from: nil), nearest: false) === page,
                              page.selectionForWord(at: pp).map({ ($0.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty }) ?? true,
                              page.annotations.allSatisfy({ !$0.bounds.insetBy(dx: -6, dy: -6).contains(pp) }),
                              wc.reader.cards.card(at: pp, on: page) == nil,
                              wc.reader.commentIcon(at: pp, on: page) == nil else { continue }
                        blank = wp; blankOnPage = pp; break search
                    }
                }
            }
            print("blank point on paper found:", blank != nil)

            guard let blank else { return }
            // Straight to the reader, as the other clicks: a posted click to a window that is not key only activates it.
            _ = blank
            if let pp = blankOnPage { click(wc, pp, on: page) }
        }))
        steps.append((0.4, {
            guard let wc = wc(), let hl = comments().first(where: { $0.type == "Highlight" }) else { return }
            print("hover icon then click blank paper folds the note: \(history[0] && !wc.isOpen(hl))")
            if !wc.isOpen(hl) { wc.setOpen(hl, true) }
            let r = wc.reader.cards.cardRect(for: hl, page: hl.page!)
            let t = wc.reader.cards.tail(for: hl, card: r)
            print("open card reaches toward its icon: \(t.map { "\($0.edge)" } ?? "no")")
        }))
        steps.append((0.4, { snap("07a2-open-card") }))
        // Clicking the icon of the note being written finishes it and leaves it open.
        steps.append((0.3, {
            guard let wc = wc(), let hl = comments().first(where: { $0.type == "Highlight" }) else { return }
            wc.beginEditing(hl, isNew: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard let c = iconCenter(wc) else { print("edit then icon: no icon"); return }
                let ed = wc.debugEditor.map { $0.convert($0.bounds, to: nil) }
                post(wc, at: c, count: 1)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    print("click icon while editing: editor closed \(wc.debugEditing == nil), card open \(wc.isOpen(hl)), editor covered icon \(ed?.contains(c) ?? false)")
                }
            }
        }))
        steps.append((1.2, {}))
        // An icon hidden under another note's open card: the click belongs to the card.
        steps.append((0.3, {
            guard let wc = wc(), let hl = comments().first(where: { $0.type == "Highlight" }), let page = hl.page else { return }
            wc.closeAll(nil)
            wc.setOpen(hl, true)
            let card = wc.reader.cards.cardRect(for: hl, page: page)
            // A word whose icon would sit inside the card.
            let probe = CGRect(x: card.minX + 20, y: card.midY - 20, width: card.width - 60, height: 14)
            guard let sel = page.selection(for: probe), let h = Comments.makeHighlight(for: sel, on: page, color: .pink) else {
                print("hidden icon: no word under card"); return
            }
            h.contents = "Under the card"
            page.addAnnotation(h)
            extraUnder = h
            guard let icon = wc.reader.cards.iconRect(for: h), card.contains(CGPoint(x: icon.midX, y: icon.midY)) else {
                print("hidden icon: its icon is not under the card"); return
            }
            let c = wc.reader.convert(wc.reader.convert(CGPoint(x: icon.midX, y: icon.midY), from: page), to: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                post(wc, at: c, count: 1)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    print("click on a card over another note's icon: hidden note opened \(wc.isOpen(h)), card still open \(wc.isOpen(hl)), card selected \(wc.reader.selectedComment === hl)")
                    h.page?.removeAnnotation(h)
                }
            }
        }))
        steps.append((1.2, {}))
        // Where a card opens for other passages: several lines, and a word at the line's end.
        var extra: [PDFAnnotation] = []
        func tryPassage(_ label: String, _ pick: @escaping (PDFPage) -> PDFSelection?) {
            steps.append((0.3, {
                guard let wc = wc(), let page = wc.reader.document?.page(at: 0), let sel = pick(page),
                      let h = Comments.makeHighlight(for: sel, on: page, color: .blue) else { print("\(label): no selection"); return }
                h.contents = "A note on this passage, $\\sum_{n \\le x} \\Lambda(n) = x + O(x e^{-c\\sqrt{\\log x}})$, long enough to wrap."
                page.addAnnotation(h)
                extra.append(h)
                wc.closeAll(nil)
                wc.reader.go(to: h.bounds, on: page)
                wc.setOpen(h, true)
                let card = wc.reader.cards.cardRect(for: h, page: page)
                let icon = wc.reader.cards.iconRect(for: h)!
                let tail = wc.reader.cards.tail(for: h, card: card)
                let coversPassage = Comments.lineRects(of: h).contains { $0.insetBy(dx: 1, dy: 1).intersects(card) }
                let gap = max(card.minX - icon.maxX, icon.minX - card.maxX, card.minY - icon.maxY, icon.minY - card.maxY)
                print(String(format: "\(label): card %@ icon, gap %.1f, covers passage \(coversPassage), covers icon \(card.intersects(icon)), point toward \(tail.map { "\($0.edge)" } ?? "none")",
                             card.minX >= icon.maxX ? "right of" : card.minY >= icon.maxY ? "above" : card.maxY <= icon.minY ? "below" : "beside", gap))
            }))
            steps.append((0.5, { snap("07a3-\(label)") }))
        }
        tryPassage("multiline") { page in
            guard let sel = page.document?.findString("We revisit the Selberg", withOptions: []).first else { return nil }
            sel.extend(atEnd: 110)
            return sel
        }
        tryPassage("line-end") { page in page.document?.findString("shows that the", withOptions: []).first }
        steps.append((0.2, {
            for h in extra { h.page?.removeAnnotation(h) }
            wc()?.reader.cards.placementsChanged(); wc()?.reader.cards.sync()
            if let wc = wc(), let p = wc.reader.document?.page(at: 0) { wc.reader.go(to: p) }
        }))
        steps.append((0.6, { snap("07b-clicked") }))
        steps.append((0.2, { wc()?.showThumbnails(nil) }))
        steps.append((0.8, { snap("07c-thumbnails") }))
        // Sidebar toggles: sample the zoom at 60 Hz while the panel slides, closing and opening.
        func sampleToggle(_ label: String, then next: (() -> Void)? = nil) {
            guard let wc = wc() else { return }
            var samples: [String] = []
            let t0 = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                samples.append(String(format: "%.0f:%.3f/%.0f%@", (CACurrentMediaTime() - t0) * 1000, wc.reader.scaleFactor,
                                      wc.reader.bounds.width, wc.split.splitViewItems[0].isCollapsed ? "c" : ""))
            }
            RunLoop.main.add(timer, forMode: .common)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                print("\(label) +1.2s: collapsed=\(wc.split.splitViewItems[0].isCollapsed) width=\(wc.reader.bounds.width) navigator hidden=\(wc.navigator.view.isHidden) frame=\(wc.navigator.view.frame)")
            }
            print("\(label): before collapsed=\(wc.split.splitViewItems[0].isCollapsed) width=\(wc.reader.bounds.width)")
            wc.split.toggleSidebar(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                timer.invalidate()
                print("\(label) samples (ms:scale/sidebar):", samples.joined(separator: " "))
                print("\(label) final: scale \(wc.reader.scaleFactor) auto \(wc.reader.autoScales)")
                if let next { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: next) }
            }
        }
        // Chained, so the second toggle never starts during the first (timers can bunch on a real screen).
        steps.append((0.6, { sampleToggle("close") { sampleToggle("open") } }))
        steps.append((4.0, { snap("07d-reopened") }))
        // The trail: jumps and long scrolls are remembered; zoom and skimming are not.
        func trailState(_ wc: DocumentWindowController) -> String {
            "back \(wc.trail.back.count) fwd \(wc.trail.forward.count) top \(wc.trail.back.last?.label ?? "-")"
        }
        func scrollBy(screens: CGFloat, steps n: Int, every dt: TimeInterval, then: @escaping () -> Void) {
            guard let wc = wc(), let doc = wc.reader.documentView else { return }
            var k = 0
            Timer.scheduledTimer(withTimeInterval: dt, repeats: true) { t in
                k += 1
                var o = doc.visibleRect.origin
                let d = wc.reader.bounds.height * screens / CGFloat(n)
                o.y += doc.isFlipped ? d : -d
                doc.scroll(o)   // kept within the document, as real scrolling is
                if k >= n { t.invalidate(); then() }
            }
        }
        steps.append((0.3, {
            guard let wc = wc(), let p = wc.reader.document?.page(at: 0) else { return }
            print("trail after the steps above:", trailState(wc))
            wc.reader.autoScales = false
            wc.reader.scaleFactor = 4
            wc.reader.go(to: PDFDestination(page: p, at: CGPoint(x: 0, y: p.bounds(for: .cropBox).maxY)))
            wc.trail.reset()
        }))
        steps.append((4.5, {
            guard let wc = wc() else { return }
            print("trail after zoom and reset:", trailState(wc))
            // Read here (4.5 s), then scroll 3 screens smoothly and stop.
            scrollBy(screens: 3, steps: 15, every: 0.03) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    print("trail after a long scroll:", trailState(wc))
                    // Skim on with short pauses (never long enough to read): nothing new.
                    scrollBy(screens: 0.6, steps: 3, every: 0.7) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            print("trail after skimming:", trailState(wc))
                            // Small steps after reading: nothing.
                            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                                scrollBy(screens: 0.8, steps: 4, every: 0.05) {
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                        print("trail after a short scroll:", trailState(wc))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }))
        steps.append((10.0, {
            guard let wc = wc(), let p = wc.reader.document?.page(at: 1) else { return }
            wc.reader.go(to: p)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                print("trail after a jump:", trailState(wc))
                let before = wc.trail.back.last
                wc.goBack(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    let h = wc.trail.here()
                    print("trail after Back:", trailState(wc), "arrived at recorded place:",
                          h.map { $0.page == before?.page && abs($0.point.y - (before?.point.y ?? 0)) < 2 } ?? false)
                    wc.goForward(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        print("trail after Forward:", trailState(wc), "on page", wc.trail.here()?.page ?? -1)
                        // ⌘[ reaches the page view first (PDFView has its own goBack:): it must use the trail.
                        let valid = wc.reader.canGoBack
                        let n = wc.trail.back.count
                        wc.reader.goBack(nil)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            print("page view Back: enabled \(valid) back \(n) -> \(wc.trail.back.count) fwd \(wc.trail.forward.count)")
                            // Zoom in a lot here, then rest: nothing recorded.
                            let before = wc.trail.back.count
                            wc.reader.scaleFactor = wc.reader.scaleFactor * 3
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                wc.reader.scaleFactor = wc.reader.scaleFactor / 3
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                    print("zoom in and out records nothing:", wc.trail.back.count == before, "fwd kept:", wc.trail.forward.count)
                                    // Jump, ⌘D, then Back at once: goes to the place before, not nowhere.
                                    if let p0 = wc.reader.document?.page(at: 0) { wc.reader.go(to: PDFDestination(page: p0, at: CGPoint(x: 0, y: 300))) }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                    let target = wc.trail.back.last
                                    wc.markPlace(nil)
                                    wc.goBack(nil)
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                        let h = wc.trail.here()
                                        print("mark then Back moves:", h.map { $0.page == target?.page && abs($0.point.y - (target?.point.y ?? 0)) < 2 } ?? false,
                                              "mark kept in forward:", wc.trail.forward.last?.marked ?? false)
                                        wc.reader.autoScales = true
                                    }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }))
        steps.append((9.0, { }))
        steps.append((1.0, {
            snap("08-final")
            func check(_ doc: PDFDocument, _ label: String) {
                let all = Comments.all(in: doc).map { $0.0 }
                let hidden = all.filter { !$0.shouldDisplay }.count
                print("\(label): \(all.count) comments, empty contents \(all.filter { ($0.contents ?? "").isEmpty }.count), hidden \(hidden), stamps \((0..<doc.pageCount).flatMap { doc.page(at: $0)!.annotations.filter { $0.type == "Stamp" } }.count)")
            }
            if let back = PDFDocument(url: out.appendingPathComponent("saved.pdf")) { check(back, "saved.pdf reopened") }
            print("window undo manager is document's: \(wc()?.window?.undoManager === wc()?.document?.undoManager)")
            // Second generation: save in place, close, reopen through the controller, edit, save, reopen.
            guard let d = wc()?.document as? NSDocument, let url = d.fileURL else { return }
            d.save(to: url, ofType: "com.adobe.pdf", for: .saveOperation) { err in
                print("saved in place", err as Any)
                d.close()
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { nd, _, e in
                    guard let nd = nd as? LemmaDocument, let pdf = nd.pdf else { print("reopen failed", e as Any); return }
                    check(pdf, "gen2")
                    print("gen2 paper macros:", PaperMacros.get(pdf))
                    let first = Comments.all(in: pdf).first!.0
                    first.contents = "Edited after reopen: $e^{i\\pi}+1=0$, naïve café — ``quoted''."
                    nd.updateChangeCount(.changeDone)
                    nd.save(to: url, ofType: "com.adobe.pdf", for: .saveOperation) { err in
                        nd.close()
                        let back = PDFDocument(url: url)!
                        check(back, "gen3")
                        print("gen3 sources:", Comments.all(in: back).map { Comments.source($0.0).prefix(40) })
                        print("selftest done")
                        if ProcessInfo.processInfo.environment["LEMMA_SELFTEST_QUIT"] != nil { exit(0) }
                    }
                }
            }
        }))

        // LEMMA_SELFTEST_NOTEICON: only add a note to each bare marked passage of the file and
        // report whether PDFKit's note icon shows where Lemma takes its click.
        if ProcessInfo.processInfo.environment["LEMMA_SELFTEST_NOTEICON"] != nil {
            steps = Array(steps[..<openSteps])
            func nativeIconRects(_ wc: DocumentWindowController) -> [CGRect] {
                func walk(_ v: NSView) -> [NSView] { v.subviews.flatMap { s in NSStringFromClass(type(of: s)).contains("CursorManagingImageView") && !s.isHidden ? [s] : walk(s) } }
                return walk(wc.reader).map { $0.convert($0.bounds, to: nil) }
            }
            func report(_ label: String) {
                guard let wc = wc(), let doc = wc.reader.document else { return }
                let icons = nativeIconRects(wc)
                for i in 0..<doc.pageCount { for a in doc.page(at: i)!.annotations where a.type != "Link" {
                    var line = "\(label) p\(i) \(a.type ?? "?") contents=\(a.contents.map { "\"\($0.prefix(20))\"" } ?? "nil") popup=\(a.popup != nil)"
                    if Comments.markupTypes.contains(a.type ?? ""), let page = a.page {
                        let want = wc.reader.convert(wc.reader.convert(Comments.passageIcon(a), from: page), to: nil)
                        line += " card=\(Comments.hasCard(a)) iconShown=\(icons.contains { $0.insetBy(dx: -4, dy: -4).intersects(want) })"
                    }
                    print(line)
                } }
                print("\(label): \(icons.count) native icons")
            }
            steps.append((0.3, { report("before") }))
            // A click on PDFKit's icon of a passage with no note (an empty note of PDFKit's own) opens Lemma's editor.
            steps.append((0.3, {
                guard let wc = wc(), let win = wc.window, let r = nativeIconRects(wc).first else { print("icon click: no icon"); return }
                let pt = CGPoint(x: r.midX, y: r.midY)
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let ev = NSEvent.mouseEvent(with: t, location: pt, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        t == .leftMouseDown ? wc.reader.mouseDown(with: ev) : wc.reader.mouseUp(with: ev)
                    }
                }
                let opened = wc.debugEditing
                print("icon click: Lemma editor opened \(opened != nil) for \(opened?.type ?? "-")")
                wc.debugRevert()
            }))
            var targets: [PDFAnnotation] = []
            steps.append((0.2, {
                guard let doc = wc()?.reader.document else { return }
                targets = (0..<doc.pageCount).flatMap { doc.page(at: $0)!.annotations.filter { Comments.markupTypes.contains($0.type ?? "") && !Comments.hasCard($0) } }
            }))
            for k in 0..<4 {
                steps.append((0.3, {
                    guard let wc = wc(), k < targets.count else { return }
                    wc.reader.go(to: targets[k].bounds, on: targets[k].page!)
                    wc.beginEditing(targets[k], isNew: false)
                    wc.debugType("Note \(k) added in Lemma.")
                }))
                steps.append((0.3, { wc()?.commitEditing() }))
                steps.append((0.6, { report("after \(k)") }))
            }
            steps.append((0.2, { exit(0) }))
        }

        // LEMMA_SELFTEST_POPUPS=<phrase>: on a file with notes, report the icons on screen (Lemma's
        // and PDFKit's) and the notes' popups; then add a note to the phrase, edit, recolour, delete
        // and undo, save in place and save a copy (saved.pdf), reporting icons after each.
        if let phrase = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_POPUPS"] {
            steps = Array(steps[..<openSteps])
            func iconViews(_ wc: DocumentWindowController) -> (lemma: [CGRect], native: [CGRect]) {
                var lemma: [CGRect] = [], native: [CGRect] = []
                func walk(_ v: NSView) {
                    for s in v.subviews {
                        let visible = !s.isHidden && s.alphaValue > 0
                        if s is NoteIconView { if visible { lemma.append(s.convert(s.bounds, to: nil)) } }
                        else if NSStringFromClass(type(of: s)).contains("CursorManagingImageView") { if visible { native.append(s.convert(s.bounds, to: nil)) } }
                        else { walk(s) }
                    }
                }
                walk(wc.reader)
                return (lemma, native)
            }
            func report(_ label: String) {
                guard let wc = wc(), let doc = wc.reader.document else { return }
                let (lemma, native) = iconViews(wc)
                var notes = 0, popupsOnPages = 0
                for i in 0..<doc.pageCount { for a in doc.page(at: i)!.annotations {
                    if a.type == "Popup" { popupsOnPages += 1 }
                    guard Comments.hasCard(a) else { continue }
                    notes += 1
                    let icon = a.type == "Text" ? Comments.stickyIcon(a) : Comments.passageIcon(a)
                    let want = wc.reader.convert(wc.reader.convert(icon, from: a.page!), to: nil)
                    let near = { (rs: [CGRect]) in rs.filter { $0.insetBy(dx: -4, dy: -4).intersects(want) }.count }
                    print("\(label) p\(i + 1) \(a.type ?? "?") \"\((a.contents ?? "").prefix(24))\" popup=\(a.popup != nil) lemmaIcons=\(near(lemma)) nativeIcons=\(near(native))")
                } }
                print("\(label): \(notes) notes, \(lemma.count) Lemma icons, \(native.count) PDFKit icons shown, \(popupsOnPages) popups on pages")
            }
            func notes() -> [PDFAnnotation] { Comments.all(in: wc()?.reader.document).map(\.0).filter(Comments.hasCard) }
            steps.append((0.6, { report("open"); snap("popups-1-open") }))
            steps.append((0.3, {
                guard let wc = wc(), let doc = wc.reader.document, let sel = doc.findString(phrase, withOptions: [.caseInsensitive]).first
                else { print("phrase not found"); return }
                wc.reader.setCurrentSelection(sel, animate: false)
                wc.addComment(nil)
                wc.debugType("Added in Lemma: $x^2$")
            }))
            steps.append((0.3, { wc()?.commitEditing(); wc()?.reader.select(nil) }))
            steps.append((0.6, { report("added"); snap("popups-2-added") }))
            steps.append((0.3, {
                guard let wc = wc(), let a = notes().first else { return }
                wc.beginEditing(a, isNew: false)
                wc.debugType(" (edited in Lemma)")
            }))
            steps.append((0.3, { wc()?.commitEditing(); wc()?.reader.select(nil) }))
            steps.append((0.3, { if let wc = wc(), notes().count > 1 { wc.debugSetColor(.blue, of: notes()[1]) } }))
            steps.append((0.3, { if let wc = wc(), notes().count > 2 { wc.deleteComment(notes()[2]) } }))
            steps.append((0.6, { report("deleted") }))
            steps.append((0.3, { undoLast() }))
            steps.append((0.6, { report("undone"); snap("popups-3-edited") }))
            steps.append((0.3, {
                guard let d = wc()?.document as? NSDocument, let url = d.fileURL else { return }
                d.save(to: url, ofType: "com.adobe.pdf", for: .saveOperation) { err in print("saved in place", err.map { "\($0)" } ?? "ok") }
            }))
            steps.append((0.6, {
                guard let d = wc()?.document as? NSDocument else { return }
                d.save(to: out.appendingPathComponent("saved.pdf"), ofType: "com.adobe.pdf", for: .saveToOperation) { err in
                    print("saved copy", err.map { "\($0)" } ?? "ok")
                }
            }))
            steps.append((0.6, { report("after save"); snap("popups-4-saved") }))
            steps.append((0.3, { exit(0) }))
        }

        // LEMMA_SELFTEST_FRESHNOTE=<phrase>: on a file with no notes, select the phrase, add a note
        // to it the way a reader does (Note button), and report whether PDFKit's icon shows.
        if let phrase = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_FRESHNOTE"] {
            steps = Array(steps[..<openSteps])
            // Every icon on screen: Lemma's and any of PDFKit's still showing.
            func icons(_ wc: DocumentWindowController) -> [CGRect] {
                func walk(_ v: NSView) -> [NSView] {
                    v.subviews.flatMap { s in (s is NoteIconView || NSStringFromClass(type(of: s)).contains("CursorManagingImageView")) && !s.isHidden && s.alphaValue > 0 ? [s] : walk(s) }
                }
                return walk(wc.reader).map { $0.convert($0.bounds, to: nil) }
            }
            func report(_ label: String) {
                guard let wc = wc(), let doc = wc.reader.document else { return }
                let shown = icons(wc)
                for i in 0..<doc.pageCount { for a in doc.page(at: i)!.annotations where a.type != "Link" {
                    var line = "\(label) p\(i) \(a.type ?? "?") contents=\(a.contents.map { "\"\($0.prefix(20))\"" } ?? "nil") popup=\(a.popup != nil)"
                    if Comments.markupTypes.contains(a.type ?? ""), let page = a.page {
                        let want = wc.reader.convert(wc.reader.convert(Comments.passageIcon(a), from: page), to: nil)
                        line += " open=\(wc.isOpen(a)) iconShown=\(shown.contains { $0.insetBy(dx: -4, dy: -4).intersects(want) })"
                    }
                    print(line)
                } }
                print("\(label): \(shown.count) icons on screen \(shown)")
            }
            steps.append((0.3, {
                guard let wc = wc(), let doc = wc.reader.document, let sel = doc.findString(phrase, withOptions: [.caseInsensitive]).first
                else { print("phrase not found"); return }
                wc.reader.setCurrentSelection(sel, animate: false)
                wc.addComment(nil)
                wc.debugType("note?")
            }))
            steps.append((0.3, { report("editing") }))
            steps.append((0.3, { wc()?.commitEditing() }))
            steps.append((0.6, { report("committed"); snap("fresh-1-committed") }))
            steps.append((0.3, { wc()?.reader.select(nil) }))
            steps.append((0.6, { report("deselected"); snap("fresh-2-deselected") }))
            // Clicks on the icon (posted to the window, through hit-testing) close and reopen the card.
            func clickIcon() {
                guard let wc = wc(), let w = wc.window, let a = wc.reader.document?.page(at: 0)?.annotations.first(where: Comments.hasCard),
                      let page = a.page else { return }
                let r = wc.reader.convert(wc.reader.convert(Comments.passageIcon(a), from: page), to: nil)
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    NSApp.postEvent(NSEvent.mouseEvent(with: t, location: CGPoint(x: r.midX, y: r.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
                }
            }
            steps.append((0.3, { clickIcon() }))
            steps.append((0.6, { report("clicked once"); snap("fresh-3-clicked") }))
            steps.append((0.3, { clickIcon() }))
            steps.append((0.6, { report("clicked twice") }))
            // A second note: highlight first, then "Add Note to Highlight".
            steps.append((0.3, {
                guard let wc = wc(), let doc = wc.reader.document, let sel = doc.findString("a phrase and add a note", withOptions: []).first else { return }
                wc.reader.setCurrentSelection(sel, animate: false)
                wc.highlightSelection(nil)
                guard let h = sel.pages.first?.annotations.last(where: { $0.type == "Highlight" && !Comments.hasCard($0) }) else { return }
                wc.beginEditing(h, isNew: false)
                wc.debugType("second")
            }))
            steps.append((0.3, { wc()?.commitEditing(); wc()?.reader.select(nil) }))
            steps.append((0.6, { report("second note"); snap("fresh-4-second") }))
            // The file as other readers get it (Preview, Acrobat): a copy saved the ordinary way.
            steps.append((0.2, {
                guard let d = wc()?.document as? NSDocument else { exit(0) }
                d.save(to: out.appendingPathComponent("saved.pdf"), ofType: "com.adobe.pdf", for: .saveToOperation) { err in
                    print("saved copy", err.map { "\($0)" } ?? "ok"); exit(0)
                }
            }))
        }

        // LEMMA_SELFTEST_JUMP=<page>: jump to the page as the outline does and report Lemma's icons
        // there at once and a moment later, and PDFKit 26's own note layers (shown or hidden);
        // then the right-click menu on a bare highlight while other text is selected.
        if let target = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_JUMP"].flatMap(Int.init) {
            steps = Array(steps[..<openSteps])
            func noteLayers(_ wc: DocumentWindowController) -> (shown: Int, hidden: Int) {
                var shown = 0, hidden = 0
                func walk(_ l: CALayer, _ inHidden: Bool) {
                    let h = inHidden || l.isHidden
                    if NSStringFromClass(type(of: l)) == "PDFPageLayerNoteEffect" { if h { hidden += 1 } else { shown += 1 } }
                    l.sublayers?.forEach { walk($0, h) }
                }
                if let l = wc.reader.layer { walk(l, false) }
                return (shown, hidden)
            }
            func report(_ label: String) {
                guard let wc = wc(), let doc = wc.reader.document, let page = doc.page(at: target - 1) else { return }
                var icons: [CGRect] = []
                func walk(_ v: NSView) { for s in v.subviews { if s is NoteIconView, !s.isHidden { icons.append(s.convert(s.bounds, to: nil)) } else { walk(s) } } }
                walk(wc.reader)
                let notes = page.annotations.filter(Comments.hasCard)
                let drawn = notes.filter { a in
                    let want = wc.reader.convert(wc.reader.convert(a.type == "Text" ? Comments.stickyIcon(a) : Comments.passageIcon(a), from: page), to: nil)
                    return icons.contains { $0.insetBy(dx: -2, dy: -2).intersects(want) }
                }
                let l = noteLayers(wc)
                print("\(label): page \(target) has \(notes.count) notes, \(drawn.count) with Lemma's icon; PDFKit note layers shown \(l.shown), hidden \(l.hidden)")
            }
            steps.append((0.6, { report("before jump") }))
            steps.append((0.2, {
                guard let wc = wc(), let page = wc.reader.document?.page(at: target - 1) else { return }
                wc.reader.go(to: page)
                report("jump, same turn")
                DispatchQueue.main.async { report("jump, next turn") }
            }))
            steps.append((0.6, { report("jump, 0.6 s later") }))
            // The menu: a bare highlight made here, then other text selected, then right-clicks.
            steps.append((0.3, {
                guard let wc = wc(), let doc = wc.reader.document, let page = doc.page(at: target - 1),
                      let words = page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine().filter({ ($0.string ?? "").count > 20 }),
                      words.count > 3, let win = wc.window else { print("menu: no text"); return }
                wc.reader.setCurrentSelection(words[1], animate: false)
                wc.highlightSelection(nil)
                wc.reader.setCurrentSelection(words[3], animate: false)
                func titles(at r: CGRect) -> [String] {
                    let at = wc.reader.convert(wc.reader.convert(CGPoint(x: r.midX, y: r.midY), from: page), to: nil)
                    guard let ev = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return [] }
                    return wc.reader.menu(for: ev)?.items.filter { !$0.isSeparatorItem && !$0.isSectionHeader }.map(\.title).filter { !$0.isEmpty } ?? []
                }
                print("menu on the bare highlight, other text selected:", titles(at: words[1].bounds(for: page)).prefix(5))
                print("menu on the selection:", titles(at: words[3].bounds(for: page)).prefix(5))
            }))
            steps.append((0.3, { exit(0) }))
        }

        // LEMMA_SELFTEST_JUMPS=20,1,20: jumps as the outline does, 1.5 s apart, logging (host clock,
        // CACurrentMediaTime) each jump, each display frame's pages in view and Lemma's icons there,
        // and where the target page's first note icon is in the window (top-left points), so a
        // screen recording can be lined up against it.
        if let list = ProcessInfo.processInfo.environment["LEMMA_SELFTEST_JUMPS"] {
            steps = Array(steps[..<openSteps])
            final class Ticker: NSObject {
                var until = 0.0, target = 0, onTick: (() -> Void)?
                @objc func tick(_ l: CADisplayLink) { if CACurrentMediaTime() < until { onTick?() } }
            }
            let ticker = Ticker()
            var link: CADisplayLink?
            steps.append((1.0, {
                guard let wc = wc() else { return }
                // LEMMA_SELFTEST_SINGLEPAGE=1: one page at a time (PDFKit's list of pages, not geometry).
                if ProcessInfo.processInfo.environment["LEMMA_SELFTEST_SINGLEPAGE"] != nil { wc.reader.displayMode = .singlePage }
                link = wc.reader.displayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
                link?.add(to: .main, forMode: .common)
                print("window", wc.window.map { "\($0.frame)" } ?? "-", "backing", wc.window?.backingScaleFactor ?? 0)
            }))
            for target in list.split(separator: ",").compactMap({ Int($0) }) {
                steps.append((1.5, {
                    guard let wc = wc(), let doc = wc.reader.document, let page = doc.page(at: target - 1), let win = wc.window else { return }
                    func icons() -> Int {
                        var n = 0
                        func walk(_ v: NSView) { for s in v.subviews { if s is NoteIconView, !s.isHidden { n += 1 } else { walk(s) } } }
                        walk(wc.reader); return n
                    }
                    let t0 = CACurrentMediaTime()
                    ticker.until = t0 + 1.2
                    ticker.onTick = {
                        let vis = wc.reader.visiblePages.map { doc.index(for: $0) + 1 }
                        print(String(format: "frame +%.1f ms vis %@ icons %d", (CACurrentMediaTime() - t0) * 1000, "\(vis)", icons()))
                    }
                    print(String(format: "jump %d t0 %.6f", target, t0))
                    wc.reader.go(to: page)
                    print(String(format: "jump returned +%.1f ms", (CACurrentMediaTime() - t0) * 1000))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        for a in page.annotations where Comments.hasCard(a) {
                            let r = wc.reader.convert(wc.reader.convert(a.type == "Text" ? Comments.stickyIcon(a) : Comments.passageIcon(a), from: page), to: nil)
                            let h = win.contentView?.frame.height ?? win.frame.height
                            print(String(format: "icon rect window-top-left %.1f %.1f %.1f %.1f", r.minX, h - r.maxY, r.width, r.height))
                        }
                    }
                }))
            }
            steps.append((1.5, { link?.invalidate(); exit(0) }))
        }

        // Each step runs its delay after the previous one finished (slow steps never bunch the rest).
        func run(_ i: Int) {
            guard i < steps.count else { return }
            let (delay, f) = steps[i]
            DispatchQueue.main.asyncAfter(deadline: .now() + (real ? max(delay, 1.4) : delay)) {
                // Each step stands for one user action: close the undo group the previous one opened,
                // as the event loop does between real events.
                let u = um()
                if let u, u.groupsByEvent { u.groupsByEvent = false }
                u?.beginUndoGrouping()
                f()
                if let u, u.groupingLevel > 0 { u.endUndoGrouping() }
                run(i + 1)
            }
        }
        run(0)
    }
}
