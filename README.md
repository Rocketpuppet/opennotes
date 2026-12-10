# OpenNotes

Free, open-source handwritten note-taking for students — a no-cost alternative to paid iPad note apps.
It is a web app you install to the iPad home screen. No account, no ads, no tracking. Notes stay on the device.

## Features
- Notebooks with lined, grid, dotted or blank paper
- Pen (even line), Pencil (width follows Apple Pencil pressure), highlighter, eraser, 6 colors, 3 sizes
- Smooth ink: strokes are curved through the input points, drawn once per display frame, and the
  Pencil is read through Safari's touch events, which report it more often than pointer events
- Pens with an eraser end or button (Surface, Wacom) erase with it
- Palm rejection: only the Pencil draws, fingers scroll (toggle **Finger draws** for devices without a pen)
- Import a PDF (lecture slides, worksheets) and write on it
- Export a notebook to PDF (Share/Print sheet → Save to Files)
- Undo / redo (Ctrl/Cmd+Z, Shift+Ctrl/Cmd+Z), works offline
- Backup / restore all notebooks as one file

## Install on iPad
1. Host the folder on any HTTPS static host (see below).
2. Open the URL in **Safari** → Share → **Add to Home Screen**.
3. Launch it from the home screen. Use **Backup** now and then: notes live only on that iPad.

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
Apple Pencil Pro squeeze and Pencil double-tap: Safari does not pass these to web pages, so they need
a native app wrapper.
Pull requests welcome. Code is plain HTML/JS with no build step: `index.html`, `app.js`, `geom.js`, `sw.js`.

## License
MIT
