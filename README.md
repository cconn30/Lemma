<h1 align="center">Lemma</h1>

<p align="center">
  <img src="docs/icon.png" width="112" alt="Lemma's icon: the Grothendieck–Riemann–Roch square, with a devil and a fire">
</p>

**A Mac PDF reader for mathematics.** Write your notes in LaTeX right beside the passage. Follow a reference such as "Theorem 4.3" or "[Har77]" even when the PDF has no links. Never lose your place in a long book, with an intelligent history that remembers where you were really reading.

Lemma looks and works like Preview, so there is nothing new to learn. What it adds is what Preview lacks when you read papers and textbooks: typeset notes, references you can follow, and a memory of where you have been. Your notes stay ordinary PDF annotations, so other readers show them too.

> **This is the Intel / macOS 15 edition of Lemma**, a fork of [LinZihong/Lemma](https://github.com/LinZihong/Lemma) on the `intel-macos15` branch. It runs natively on Intel Macs and on macOS 15. Every feature of the original is here. The only difference is cosmetic: on macOS 15 the hint bubble and the "Done" buttons are drawn in the standard macOS style, because Liquid Glass first appeared in macOS 26.

## Install

### Requirements

| | |
|---|---|
| **Mac** | Intel (x86_64) or Apple silicon |
| **macOS** | 15 Sequoia or later |
| **Tools** | Apple's Command Line Tools (Swift 6.0 or later), or Xcode 16 or later |
| **Tested on** | 2019 MacBook Pro 16″, Intel Core i9-9880H, macOS 15.7 |

The downloadable release on the original project is built for **Apple silicon and macOS 26 only**, so it will not open on an Intel Mac. On an Intel Mac, build Lemma yourself as described below. It takes a couple of minutes, and a copy you build yourself opens without any security warning.

### 1. Install Apple's command line tools (once)

If you don't have Xcode, open Terminal and run:

```sh
xcode-select --install
```

then click **Install** in the window that appears. To check that Swift is ready, run `swift --version`: it should say 6.0 or later.

### 2. Build and install Lemma

```sh
git clone -b intel-macos15 https://github.com/cconn30/Lemma.git
cd Lemma
./build.sh
mv build.noindex/Lemma.app /Applications/
```

`./build.sh` compiles a release build for your Mac's own processor and puts it in `build.noindex/Lemma.app`. The first build takes about a minute on an Intel Core i9.

Then open **Lemma** from Applications, Launchpad or Spotlight. To make it open PDFs by default, select any PDF in Finder, choose **File › Get Info**, set **Open with** to Lemma and click **Change All…**.

Or ask your coding agent (Claude Code, for example):

> Clone the `intel-macos15` branch of https://github.com/cconn30/Lemma, build it with `./build.sh`, and move `build.noindex/Lemma.app` to my Applications folder.

### Updating

```sh
cd Lemma
git pull
./build.sh
rm -rf /Applications/Lemma.app && mv build.noindex/Lemma.app /Applications/
```

### If something goes wrong

- **`swift-tools-version` or "requires macOS 26" errors:** you are on the original `main` branch. Run `git checkout intel-macos15`, then build again.
- **"xcrun: error: invalid active developer path":** the command line tools are missing. Run `xcode-select --install`.
- **The build fails for another reason:** `./build.sh` prints the first errors. The full log is in `/tmp/lemma-build.log`.

### On Apple silicon with macOS 26

This branch builds there too. Built with Xcode 26, it uses Liquid Glass as the original does. You can also use the original project's [release download](https://github.com/LinZihong/Lemma/releases/latest).

---

## What makes it different

### Notes in LaTeX, typeset on the page
Select a passage and press **⌃⌘N**, then type, with math between `$…$` or `\[…\]`. Press **⌘↩** and the note is typeset in a card beside the passage (in Charter, or a font you choose, with math sized to match). Notes fold into a small icon, as in Preview: click it to read, click again to put it away.

- `align`, `gather`, matrices, `cases` and commutative diagrams (`CD`); `theorem` and `proof` environments; lists; `\emph` and `\textbf`.
- Your own macros (`\R`, `\Z`, `\Hom` and more come built in), plus macros for one paper, saved inside that PDF.
- No TeX installation: MathJax runs inside the app, offline.

### References you can follow, even without links
Plenty of books and scans come without links. Hold **⌘** over "Theorem 4.3", "(5.3)", "(II, Ex. 3.5)", "Section III.1", "§2", "[Har77]" or "see p. 34" and a preview of the target appears. **⌘-click** goes there.

- Lemma reads the book's own numbering in the background: theorem labels, equation numbers, the printed contents, the bibliography, page labels. Where the PDF has links of its own, those win.
- **View ▸ Detected References** shows what it found: every statement, section and bibliography entry it recognised, every reference that points to one, and why some references are not followed.

### You never lose your place
- **A history that knows what reading looks like.** Back and Forward (⌘[ and ⌘]) work as in a browser, but Lemma decides by itself which places are worth keeping:
  - where you were when you jumped (a link, a reference, the contents, search, the next note);
  - where you had stopped to read for a few seconds before scrolling more than a couple of screens away, say to look up a definition;
  - but not the pages you skimmed past, or turned one after another while reading on;
  - and places within half a screen of each other count as one, so the list stays short.
- **⌘D** remembers the place you are reading, and **Go ▸ Recent Places** lists every remembered place, with a preview of each.
- Each book reopens at the page, zoom and window size it had last time. New windows open a step aside instead of covering the last one.
- Hovering a link previews where it goes before you click.

### Made to work alongside Preview
- Every note is a standard PDF annotation, with its LaTeX source as the note's text. Preview shows it as a highlight with a note, and you can read and edit it there.
- Notes you save in Lemma open in Preview, and old notes that Preview had stopped showing come back.
- Opening a file never changes it: only your own edits are written.
- Notes made in other readers (highlights with text, sticky notes, text boxes) are Lemma notes too, with any `$…$` typeset.

---

## Everyday use

| To | Do |
|---|---|
| Add a note to a passage | Select text, then **⌃⌘N** (or the Note button) |
| Add a note anywhere | **⌃⌘N** with nothing selected, then click on the page |
| Highlight without a note | **⌃⌘H** (or the pen button); the colour menu sits beside it |
| Finish or cancel writing | **⌘↩** or **Esc** to finish; **⌘.** discards the edit |
| Open or close a note | Click its icon or its passage; **⌥⇧⌘→ / ←** opens or closes them all |
| Edit, move, delete | Double-click the card to edit, drag to move, **⌫** to delete; **⌘Z** undoes |
| Change a note's colour | Right-click it and pick a colour, or use the swatches in the editor |
| Jump between notes | **⌃⌘↓ / ↑** |
| Follow a reference | Hold **⌘** to preview, **⌘-click** to go |
| Go back and forward | **⌘[** and **⌘]** |
| Remember this place | **⌘D**; then **Go ▸ Recent Places** |
| Sidebar: contents, pages, notes | **⌥⌘2**, **⌥⌘3**, **⌥⌘4**; filter notes with **⌥⌘F** |
| Search | **⌘F** |

The **Notes** sidebar lists every note in reading order, typeset, with a filter. **Settings** sets your name as the notes' author, the default colour, the note font (Charter, New York, STIX Two, Latin Modern and others), whether notes start open, and whether PDFs open in windows or tabs.

## Sharing your notes

- **File ▸ Export Reading Copy** writes a copy with every note typeset on the page, for anyone without Lemma.
- **Tools ▸ Export Notes as Markdown** writes every note with its passage, keeping the LaTeX.
- Or just send the PDF: other readers show your notes as ordinary highlights with text.

## Good to know

- **Preview's note icons**: Preview colours a note's icon only when the highlight uses one of Preview's own colours. Lemma's lighter highlights therefore show a yellow icon there; the highlight itself keeps its colour.
- **Sticky notes**: Preview lists notes placed "anywhere" (sticky notes) but does not let you edit those written by Lemma, so edit them in Lemma.
- **Protected PDFs**: a signed PDF, or one whose permissions forbid comments, opens read-only. Encrypted PDFs that allow comments work normally and stay encrypted.
- **What Lemma writes**: notes and highlights, their pop-ups, `/LemmaCard` on a note whose card you moved, and `/LemmaMacros` for the paper's macros. Other readers ignore the last two. Nothing else in the PDF changes.

---

## For developers

```sh
./build.sh            # → build.noindex/Lemma.app (ad-hoc signed; ".noindex" keeps it out of Spotlight)
```

- `Resources/lemma-mathjax.js` is generated from `mathjax/entry.js` by `mathjax/build-mathjax.sh`; only that step needs node.
- The app icon is drawn by `tools/make-icon.swift`, a homage to Grothendieck's 1971 Riemann–Roch note, drawn from scratch (`docs/icon.png` is a copy at 512 px for this page). Other designs are in `tools/icon-proposals/`.
- `tools/selftest.sh [outdir]` drives the UI on a copy of the sample paper (add, edit, open and close, colour, drag, delete, undo, search, reading copy, save, reopen) and writes snapshots; `tools/realshots.sh` runs it on screen.
- `tools/popups/` checks that saved files keep every note linked to its pop-up.
- `Lemma --inspect file.pdf` lists a file's annotations as Lemma reads them; `Lemma --font-sheet out.png` renders one note in every font.
- Environment switches starting with `LEMMA_SELFTEST`, `LEMMA_WINDOW_TEST`, `LEMMA_PLACES_TEST` and `LEMMA_SHOW_REFERENCES` run focused checks. Each is described where it is read in `Sources/Lemma/DebugScript.swift`.
- `Samples/sample-paper.tex` is the source of the sample paper.

## Credits

Math is typeset by [MathJax](https://www.mathjax.org) 3.2.2 running in JavaScriptCore and drawn as outlines (Apache License 2.0). Latin Modern is bundled under the GUST Font License; the other note fonts come with macOS. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## License

Copyright © 2026 Zihong Lin.

Lemma is free software: you can redistribute it and/or modify it under the terms of the [GNU General Public License](LICENSE), version 3 or (at your option) any later version. It is distributed in the hope that it will be useful, but without any warranty; see the license for details.
