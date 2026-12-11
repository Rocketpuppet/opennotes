# OpenNotes

Free, open-source handwritten note-taking for students — a no-cost alternative to paid iPad note apps.
It is a web app you install to the iPad home screen. No account, no ads, no tracking. Notes stay on the device.

## Features
- Notebooks with lined, grid, dotted or blank paper
- Pen (even line), Pencil (width follows Apple Pencil pressure), highlighter, eraser, 6 colors, 3 sizes
- Smooth, low-latency ink: strokes are curved through the input points, drawn once per display
  frame, and the Pencil is read through Safari's touch events, which report it more often than
  pointer events
- Pens with an eraser end or button (Surface, Wacom) erase with it
- Palm rejection: only the Pencil draws, fingers scroll (toggle **Finger draws** for devices without a pen)
- Import a PDF (lecture slides, worksheets) as a notebook, or add its pages to an existing one
- Add pictures to a page: drag to move, drag the corner to resize, then tap Place
- Export a notebook to PDF (Share/Print sheet → Save to Files)
- Undo / redo (Ctrl/Cmd+Z, Shift+Ctrl/Cmd+Z), works offline
- Backup / restore all notebooks as one file

## Install on iPad
1. Host the folder on any HTTPS static host (see below).
2. Open the URL in **Safari** → Share → **Add to Home Screen**.
3. Launch it from the home screen. Use **Backup** now and then: notes live only on that iPad.

## Native iPad app (`ios/`)
A fully native SwiftUI app built on PencilKit, Apple's own low-latency ink engine:
- Pen (even line), Pencil (pressure), Highlighter, Eraser and Lasso (select and move ink)
- Apple Pencil Pro squeeze: hold to erase, let go to return to your tool (iPadOS 17.5+)
- Stabilizer (Off / Light / Strong): smooths shaky strokes and straightens nearly straight lines
- Highlighter always sits under your writing
- Every notebook has a Journal (pages) and an endless Whiteboard
- The Pencil draws; fingers scroll and pinch-zoom the page, which stays sharp at any zoom
- Notebooks with covers, PDF import, pictures (long-press a picture with a finger to move or
  delete it), export to PDF, and notebooks visible in the Files app (On My iPad > OpenNotes)

Needs iPadOS 17 or later. Its notebooks are separate from the web version's.

Each push that changes `ios/` builds an unsigned `.ipa` on GitHub Actions (Actions tab → "iPad app" →
artifact **OpenNotes-unsigned-ipa**). To install it:
- **Just you, free:** sign and install it from Windows or Mac with [Sideloadly](https://sideloadly.io)
  and your Apple ID. Apps signed with a free Apple ID stop opening after 7 days: re-sign it then.
- **For students:** publish it on the App Store or TestFlight. That needs an Apple Developer account
  (99 USD a year) and signing set up in the workflow.

## Host it for free (GitHub Pages)
Push this folder to a GitHub repository → Settings → Pages → deploy from the `main` branch root.
Your app is at `https://<user>.github.io/<repo>/`. Any static host works (Netlify, Cloudflare Pages).

## Run locally
```
python -m http.server 8000
```
Open http://localhost:8000. Run the self-check with `node test.mjs`.

## Not included (yet)
Text boxes, images, lasso/move, audio recording, cloud sync, search of handwriting, zoom beyond browser pinch-zoom.
Pull requests welcome. Code is plain HTML/JS with no build step: `index.html`, `app.js`, `geom.js`, `sw.js`.

## License
MIT
