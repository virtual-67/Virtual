import AppKit
import CoreGraphics
import UniformTypeIdentifiers
import WebKit

/// Payload für Drag & Drop über die JS-Brücke, wenn das Overlay wegen eines Kiosk- oder
/// Vollbildfensters über Ebene 500 bleiben muss (dort liefert macOS CoreDrag keine Drops).
struct BrowserDragPayload: Equatable {
    struct FileItem: Equatable {
        let name: String
        let mimeType: String
        let base64: String
    }

    var files: [FileItem] = []
    var strings: [String: String] = [:]

    var isEmpty: Bool { files.isEmpty && strings.isEmpty }

    func jsDictionary() -> [String: Any] {
        [
            "files": files.map { ["name": $0.name, "mimeType": $0.mimeType, "base64": $0.base64] },
            "strings": strings,
        ]
    }

    static let maxFiles = 20
    static let maxTotalBytes = 50 * 1024 * 1024
    private static let maxStringLength = 1_000_000
    private static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    private static let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    private static let webpType = NSPasteboard.PasteboardType("public.webp")
    private static let heicType = NSPasteboard.PasteboardType("public.heic")
    private static let publicURLType = NSPasteboard.PasteboardType("public.url")
    private static let utf8TextType = NSPasteboard.PasteboardType("public.utf8-plain-text")

    /// Eingefrorener Zustand eines laufenden externen Drags.
    /// macOS/Finder leert `NSPasteboard(name: .drag)` oft sofort beim Loslassen der Maustaste –
    /// darum merken wir uns Dateipfade, In-Memory-Bilddaten und Texte schon während des Ziehens
    /// und laden die Dateibytes erst beim eigentlichen Drop von der Platte.
    struct Snapshot: Equatable {
        struct InMemoryFile: Equatable {
            let name: String
            let mimeType: String
            let data: Data
        }

        var fileURLs: [URL] = []
        var inMemoryFiles: [InMemoryFile] = []
        var strings: [String: String] = [:]

        var isEmpty: Bool {
            fileURLs.isEmpty && inMemoryFiles.isEmpty && strings.isEmpty
        }

        var preview: BrowserDragPayload {
            var files = fileURLs.map {
                FileItem(name: $0.lastPathComponent, mimeType: BrowserDragPayload.mimeType(for: $0), base64: "")
            }
            if files.isEmpty {
                files = inMemoryFiles.map {
                    FileItem(name: $0.name, mimeType: $0.mimeType, base64: "")
                }
            }
            return BrowserDragPayload(files: files, strings: strings)
        }

        func full(maxTotalBytes: Int = BrowserDragPayload.maxTotalBytes) -> BrowserDragPayload {
            var payload = BrowserDragPayload(files: [], strings: strings)
            var remaining = maxTotalBytes

            for url in fileURLs.prefix(BrowserDragPayload.maxFiles) {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= remaining, let data = try? Data(contentsOf: url), data.count <= remaining else {
                    continue
                }
                remaining -= data.count
                payload.files.append(FileItem(name: url.lastPathComponent,
                                              mimeType: BrowserDragPayload.mimeType(for: url),
                                              base64: data.base64EncodedString()))
            }

            if payload.files.isEmpty {
                for item in inMemoryFiles.prefix(BrowserDragPayload.maxFiles) {
                    guard item.data.count <= remaining else { continue }
                    remaining -= item.data.count
                    payload.files.append(FileItem(name: item.name,
                                                  mimeType: item.mimeType,
                                                  base64: item.data.base64EncodedString()))
                }
            }
            return payload
        }
    }

    /// Erfasst Dateipfade, In-Memory-Bilder und Texte sofort, solange das Drag-Pasteboard befüllt ist.
    static func snapshot(from pasteboard: NSPasteboard, maxTotalBytes: Int = maxTotalBytes) -> Snapshot {
        var snap = Snapshot()
        let urls = fileURLs(from: pasteboard)
        for url in urls.prefix(maxFiles) {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            snap.fileURLs.append(url)
        }

        if snap.fileURLs.isEmpty {
            if let png = pasteboard.data(forType: .png), png.count <= maxTotalBytes {
                snap.inMemoryFiles.append(.init(name: "image.png", mimeType: "image/png", data: png))
            } else if let jpg = pasteboard.data(forType: jpegType), jpg.count <= maxTotalBytes {
                snap.inMemoryFiles.append(.init(name: "image.jpg", mimeType: "image/jpeg", data: jpg))
            } else if let webp = pasteboard.data(forType: webpType), webp.count <= maxTotalBytes {
                snap.inMemoryFiles.append(.init(name: "image.webp", mimeType: "image/webp", data: webp))
            } else if let heic = pasteboard.data(forType: heicType), heic.count <= maxTotalBytes {
                snap.inMemoryFiles.append(.init(name: "image.heic", mimeType: "image/heic", data: heic))
            } else if let tiff = pasteboard.data(forType: .tiff),
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]),
                      png.count <= maxTotalBytes {
                snap.inMemoryFiles.append(.init(name: "image.png", mimeType: "image/png", data: png))
            } else if let image = NSImage(pasteboard: pasteboard),
                      let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]),
                      png.count <= maxTotalBytes {
                snap.inMemoryFiles.append(.init(name: "image.png", mimeType: "image/png", data: png))
            }
        }

        let rawURL = pasteboard.string(forType: .URL) ?? pasteboard.string(forType: publicURLType)
        if let urlString = rawURL, !urlString.isEmpty, !urlString.hasPrefix("file://") {
            let trimmed = String(urlString.prefix(maxStringLength))
            snap.strings["text/uri-list"] = trimmed
            if snap.strings["text/plain"] == nil {
                snap.strings["text/plain"] = trimmed
            }
        }
        if let html = pasteboard.string(forType: .html), !html.isEmpty {
            snap.strings["text/html"] = String(html.prefix(maxStringLength))
        }
        let rawText = pasteboard.string(forType: .string) ?? pasteboard.string(forType: utf8TextType)
        if let text = rawText, !text.isEmpty {
            snap.strings["text/plain"] = String(text.prefix(maxStringLength))
        }

        return snap
    }

    /// Liest nur leichte Metadaten (Dateinamen, MIME-Typen, Texte) für `dragenter`/`dragover`,
    /// ohne Dateien von der Platte zu lesen.
    static func preview(from pasteboard: NSPasteboard) -> BrowserDragPayload {
        extract(from: pasteboard, includeFileData: false, maxTotalBytes: 0)
    }

    /// Liest die vollständigen Daten erst beim tatsächlichen Loslassen über dem Browserfenster.
    static func full(from pasteboard: NSPasteboard, maxTotalBytes: Int = maxTotalBytes) -> BrowserDragPayload {
        extract(from: pasteboard, includeFileData: true, maxTotalBytes: maxTotalBytes)
    }

    static func mimeType(for url: URL) -> String {
        let ext = url.pathExtension
        if !ext.isEmpty, let mime = UTType(filenameExtension: ext)?.preferredMIMEType {
            return mime
        }
        return "application/octet-stream"
    }

    private static func extract(from pasteboard: NSPasteboard, includeFileData: Bool,
                                maxTotalBytes: Int) -> BrowserDragPayload {
        if includeFileData {
            return snapshot(from: pasteboard, maxTotalBytes: maxTotalBytes).full(maxTotalBytes: maxTotalBytes)
        }
        return snapshot(from: pasteboard, maxTotalBytes: Self.maxTotalBytes).preview
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var result: [URL] = []
        var seen: Set<String> = []
        func append(_ rawURL: URL) {
            let resolved = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
            guard resolved.isFileURL else { return }
            if seen.insert(resolved.path).inserted {
                result.append(resolved)
            }
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                append(url)
            }
        }
        if let items = pasteboard.pasteboardItems {
            for item in items {
                if let raw = item.string(forType: .fileURL), let url = URL(string: raw) {
                    append(url)
                }
            }
        }
        if result.isEmpty, let paths = pasteboard.propertyList(forType: filenamesType) as? [String] {
            for path in paths {
                append(URL(fileURLWithPath: path))
            }
        }
        return result
    }
}

/// Brücke für HTML5-Drag-&-Drop innerhalb von `WKWebView` und externe Drops über
/// `NSPasteboard(name: .drag)`, solange das Overlay-Fenster im Kiosk-/Vollbildmodus
/// über Ebene 500 (`kCGDraggingWindowLevel`) bleiben muss.
enum BrowserDragBridge {
    static func makeUserScript() -> WKUserScript {
        WKUserScript(source: scriptSource, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    static let scriptSource: String = #"""
    (function() {
        if (window.__virtualDragBridge) return;

        const MSG_SET = '__virtualDragBridgeSetEnabled';
        const MSG_QUERY = '__virtualDragBridgeQueryEnabled';
        const MSG_EXT_MOVE = '__virtualDragBridgeExtMove';
        const MSG_EXT_DROP = '__virtualDragBridgeExtDrop';
        const MSG_EXT_LEAVE = '__virtualDragBridgeExtLeave';

        let enabled = false;
        let dispatching = false;
        let inPage = null;
        let external = null;
        const trackedSetData = new WeakMap();
        const syntheticItemFiles = new WeakMap();

        // In WebKit liefert DataTransfer.getData() während dragstart manchmal nichts oder
        // unvollständige Daten. Mitgehörte setData/clearData-Aufrufe retten alle Typen.
        if (typeof DataTransfer !== 'undefined' && DataTransfer.prototype) {
            const origSetData = DataTransfer.prototype.setData;
            const origClearData = DataTransfer.prototype.clearData;
            if (typeof origSetData === 'function') {
                DataTransfer.prototype.setData = function(format, data) {
                    try {
                        let map = trackedSetData.get(this);
                        if (!map) {
                            map = new Map();
                            trackedSetData.set(this, map);
                        }
                        const key = String(format);
                        const lower = key.toLowerCase();
                        const normalized = lower === 'text' ? 'text/plain' : (lower === 'url' ? 'text/uri-list' : key);
                        map.set(normalized, String(data));
                    } catch (_) {}
                    return origSetData.call(this, format, data);
                };
            }
            if (typeof origClearData === 'function') {
                DataTransfer.prototype.clearData = function(format) {
                    try {
                        const map = trackedSetData.get(this);
                        if (map) {
                            if (typeof format === 'undefined') {
                                map.clear();
                            } else {
                                const key = String(format);
                                const lower = key.toLowerCase();
                                const normalized = lower === 'text' ? 'text/plain' : (lower === 'url' ? 'text/uri-list' : key);
                                map.delete(key);
                                map.delete(normalized);
                            }
                        }
                    } catch (_) {}
                    return origClearData.apply(this, arguments);
                };
            }
        }

        // WebKit liefert für synthetische DataTransfer-Dateien ein FileSystemFileEntry,
        // dessen .file() mit NotFoundError abbricht. Für unsere Dateien liefern wir das echte File.
        if (typeof DataTransferItem !== 'undefined' && DataTransferItem.prototype &&
            typeof DataTransferItem.prototype.webkitGetAsEntry === 'function') {
            const origWebkitGetAsEntry = DataTransferItem.prototype.webkitGetAsEntry;
            DataTransferItem.prototype.webkitGetAsEntry = function() {
                const file = syntheticItemFiles.get(this);
                if (file) {
                    return {
                        isFile: true,
                        isDirectory: false,
                        name: file.name,
                        fullPath: '/' + file.name,
                        filesystem: null,
                        file: function(successCallback) {
                            if (typeof successCallback === 'function') successCallback(file);
                        }
                    };
                }
                return origWebkitGetAsEntry.call(this);
            };
        }

        function decodeBase64(b64) {
            const bin = atob(b64);
            const bytes = new Uint8Array(bin.length);
            for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
            return bytes;
        }

        function makeDataTransfer(payload, effectAllowed, dropEffect) {
            const dt = new DataTransfer();
            const strings = (payload && payload.strings) || {};
            for (const key of Object.keys(strings)) {
                try { dt.setData(key, String(strings[key])); } catch (_) {}
            }
            const files = (payload && payload.files) || [];
            for (const item of files) {
                try {
                    const bytes = item.base64 ? decodeBase64(item.base64) : new Uint8Array(0);
                    const file = new File([bytes], item.name || 'file', {
                        type: item.mimeType || 'application/octet-stream'
                    });
                    const beforeLen = dt.items.length;
                    dt.items.add(file);
                    if (dt.items.length > beforeLen) {
                        syntheticItemFiles.set(dt.items[dt.items.length - 1], file);
                    }
                } catch (_) {}
            }
            try {
                Object.defineProperty(dt, 'effectAllowed', {
                    value: effectAllowed || 'all',
                    writable: true,
                    configurable: true
                });
            } catch (_) {}
            try {
                Object.defineProperty(dt, 'dropEffect', {
                    value: dropEffect || 'none',
                    writable: true,
                    configurable: true
                });
            } catch (_) {}
            return dt;
        }

        function deepElementFromPoint(doc, x, y) {
            let el = null;
            try { el = doc.elementFromPoint(x, y); } catch (_) { el = null; }
            while (el && el.shadowRoot) {
                let inner = null;
                try { inner = el.shadowRoot.elementFromPoint(x, y); } catch (_) { inner = null; }
                if (!inner || inner === el) break;
                el = inner;
            }
            return el || doc.body || doc.documentElement;
        }

        function resolveTarget(x, y) {
            let doc = document;
            let win = window;
            let cx = x;
            let cy = y;
            for (let depth = 0; depth < 8; depth++) {
                const el = deepElementFromPoint(doc, cx, cy);
                if (!el) return { element: doc.body || doc.documentElement, doc, win, x: cx, y: cy };
                if (el.tagName === 'IFRAME' || el.tagName === 'FRAME') {
                    const rect = el.getBoundingClientRect();
                    const style = win.getComputedStyle(el);
                    const lx = cx - rect.left - (parseFloat(style.borderLeftWidth) || 0) - (parseFloat(style.paddingLeft) || 0);
                    const ly = cy - rect.top - (parseFloat(style.borderTopWidth) || 0) - (parseFloat(style.paddingTop) || 0);
                    try {
                        const childDoc = el.contentDocument;
                        const childWin = el.contentWindow;
                        if (childDoc && childWin) {
                            doc = childDoc;
                            win = childWin;
                            cx = lx;
                            cy = ly;
                            continue;
                        }
                    } catch (_) {
                        return { crossOriginFrame: el, localX: lx, localY: ly };
                    }
                    if (el.contentWindow) {
                        return { crossOriginFrame: el, localX: lx, localY: ly };
                    }
                }
                return { element: el, doc, win, x: cx, y: cy };
            }
            return { element: doc.body || doc.documentElement, doc, win, x: cx, y: cy };
        }

        function dispatchDragEvent(win, target, type, x, y, dt, relatedTarget, buttons) {
            if (!target) return null;
            const Ctor = (win && win.DragEvent) || DragEvent;
            const ev = new Ctor(type, {
                bubbles: true,
                cancelable: type !== 'dragleave' && type !== 'dragend',
                composed: true,
                view: win || window,
                clientX: x,
                clientY: y,
                screenX: (win ? win.screenX : window.screenX) + x,
                screenY: (win ? win.screenY : window.screenY) + y,
                buttons: buttons,
                relatedTarget: relatedTarget || null,
                dataTransfer: dt
            });
            dispatching = true;
            try {
                target.dispatchEvent(ev);
            } finally {
                dispatching = false;
            }
            return ev;
        }

        function isTextInput(el) {
            if (!el || el.nodeType !== 1) return false;
            if (el.isContentEditable) return true;
            if (el.tagName === 'TEXTAREA' && !el.disabled && !el.readOnly) return true;
            if (el.tagName === 'INPUT' && !el.disabled && !el.readOnly) {
                const t = (el.type || 'text').toLowerCase();
                return ['text', 'search', 'url', 'email', 'tel', 'password', 'number'].includes(t);
            }
            return false;
        }

        function insertTextIntoEditable(el, text) {
            if (!text || !isTextInput(el)) return false;
            try { el.focus(); } catch (_) {}
            if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') {
                const start = typeof el.selectionStart === 'number' ? el.selectionStart : el.value.length;
                const end = typeof el.selectionEnd === 'number' ? el.selectionEnd : el.value.length;
                const next = el.value.slice(0, start) + text + el.value.slice(end);
                const proto = el.tagName === 'TEXTAREA'
                    ? (window.HTMLTextAreaElement && window.HTMLTextAreaElement.prototype)
                    : (window.HTMLInputElement && window.HTMLInputElement.prototype);
                const desc = proto ? Object.getOwnPropertyDescriptor(proto, 'value') : null;
                if (desc && typeof desc.set === 'function') {
                    desc.set.call(el, next);
                } else {
                    el.value = next;
                }
                const pos = start + text.length;
                try { el.setSelectionRange(pos, pos); } catch (_) {}
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
                return true;
            }
            if (el.isContentEditable) {
                try {
                    const doc = el.ownerDocument || document;
                    if (doc.execCommand && doc.execCommand('insertText', false, text)) return true;
                } catch (_) {}
                el.textContent = (el.textContent || '') + text;
                el.dispatchEvent(new Event('input', { bubbles: true }));
                return true;
            }
            return false;
        }

        function findFileInput(el) {
            if (!el || el.nodeType !== 1) return null;
            if (el.tagName === 'INPUT' && (el.type || '').toLowerCase() === 'file') return el;
            const closest = el.closest ? el.closest('input[type="file"]') : null;
            if (closest) return closest;
            const label = el.closest ? el.closest('label') : null;
            if (label && label.control && label.control.tagName === 'INPUT' &&
                (label.control.type || '').toLowerCase() === 'file') {
                return label.control;
            }
            return null;
        }

        function acceptMatchesFiles(accept, files) {
            if (!accept || !accept.trim()) return true;
            if (!files || !files.length) return true;
            const tokens = accept.split(',').map(s => s.trim().toLowerCase()).filter(Boolean);
            if (!tokens.length) return true;
            for (const file of Array.from(files)) {
                const mime = (file.type || '').toLowerCase();
                const name = (file.name || '').toLowerCase();
                const matched = tokens.some(tok => {
                    if (tok === '*/*') return true;
                    if (tok.endsWith('/*')) return mime.startsWith(tok.slice(0, -1));
                    if (tok.startsWith('.')) return name.endsWith(tok);
                    return mime === tok;
                });
                if (!matched) return false;
            }
            return true;
        }

        function findBestFileInput(target, files) {
            const direct = findFileInput(target);
            if (direct && !direct.disabled) return direct;

            const doc = (target && target.ownerDocument) || document;
            if (!doc || typeof doc.querySelectorAll !== 'function') return null;

            const scopes = [];
            if (target && target.closest) {
                const form = target.closest('form');
                if (form) scopes.push(form);
                const main = target.closest('main');
                if (main && main !== form) scopes.push(main);
            }
            scopes.push(doc);

            const allImages = Boolean(files && files.length > 0 && Array.from(files).every(f =>
                /^image\//i.test(f.type || '') || /\.(png|jpe?g|gif|webp|heic|bmp|svg)$/i.test(f.name || '')
            ));

            for (const scope of scopes) {
                const candidates = Array.from(scope.querySelectorAll('input[type="file"]'))
                    .filter(inp => !inp.disabled);
                if (!candidates.length) continue;

                const scored = candidates
                    .filter(inp => acceptMatchesFiles(inp.accept, files))
                    .map(inp => {
                        let score = 0;
                        const accept = (inp.accept || '').trim().toLowerCase();
                        const id = ((inp.id || '') + ' ' + (inp.name || '')).toLowerCase();
                        if (inp.hasAttribute('capture') || id.includes('camera')) score -= 100;
                        if (!accept || accept === '*/*') score += 20;
                        if (allImages && accept.includes('image/')) score += 15;
                        if (id.includes('file') || id.includes('upload') || id.includes('attach')) score += 10;
                        if (inp.multiple) score += 5;
                        return { inp, score };
                    })
                    .sort((a, b) => b.score - a.score);

                if (scored.length > 0 && scored[0].score > -50) {
                    return scored[0].inp;
                }
            }
            return null;
        }

        function assignFilesToInput(fileInput, fileList) {
            if (!fileInput || !fileList || !fileList.length) return false;
            try {
                const dt = new DataTransfer();
                const limit = fileInput.multiple ? fileList.length : 1;
                for (let i = 0; i < limit; i++) {
                    if (fileList[i]) dt.items.add(fileList[i]);
                }
                if (!dt.files.length) return false;
                fileInput.files = dt.files;
                fileInput.dispatchEvent(new Event('input', { bubbles: true }));
                fileInput.dispatchEvent(new Event('change', { bubbles: true }));
                return true;
            } catch (_) {
                return false;
            }
        }

        // Fallback für schmale/mobile Layouts (z. B. ChatGPT < 768 px), die eigene dragover/drop-Handler
        // abschalten, aber ein <input type="file"> im Composer haben. Läuft erst in der Bubble-Phase
        // auf window und greift nur ein, wenn die Seite selbst kein preventDefault() aufgerufen hat.
        window.addEventListener('dragover', function(e) {
            if (dispatching || e.defaultPrevented) return;
            const types = e.dataTransfer && e.dataTransfer.types ? Array.from(e.dataTransfer.types) : [];
            if (!types.includes('Files')) return;
            const fallback = findBestFileInput(e.target, null);
            if (!fallback) return;
            e.preventDefault();
            try { e.dataTransfer.dropEffect = 'copy'; } catch (_) {}
        }, false);

        window.addEventListener('drop', function(e) {
            if (dispatching || e.defaultPrevented) return;
            const files = e.dataTransfer && e.dataTransfer.files;
            if (!files || !files.length) return;
            const fallback = findBestFileInput(e.target, files);
            if (!fallback) return;
            e.preventDefault();
            assignFilesToInput(fallback, files);
        }, false);

        function defaultDropEffect(effectAllowed) {
            switch (effectAllowed) {
                case 'move':
                case 'copyMove':
                case 'linkMove':
                    return 'move';
                case 'link':
                case 'copyLink':
                    return 'link';
                case 'none':
                    return 'none';
                default:
                    return 'copy';
            }
        }

        function createGhost(source, x, y) {
            if (!source || source.nodeType !== 1 || !document.body) return null;
            try {
                const rect = source.getBoundingClientRect();
                if (rect.width <= 0 || rect.height <= 0) return null;
                const clone = source.cloneNode(true);
                const maxW = Math.min(rect.width, 320);
                const maxH = Math.min(rect.height, 220);
                clone.style.position = 'fixed';
                clone.style.left = '0px';
                clone.style.top = '0px';
                clone.style.width = maxW + 'px';
                clone.style.maxHeight = maxH + 'px';
                clone.style.overflow = 'hidden';
                clone.style.margin = '0';
                clone.style.pointerEvents = 'none';
                clone.style.opacity = '0.72';
                clone.style.zIndex = '2147483647';
                clone.style.boxShadow = '0 8px 24px rgba(0,0,0,0.22)';
                const offsetX = Math.max(0, Math.min(x - rect.left, maxW));
                const offsetY = Math.max(0, Math.min(y - rect.top, maxH));
                clone.style.transform = `translate3d(${x - offsetX}px, ${y - offsetY}px, 0)`;
                document.body.appendChild(clone);
                return { el: clone, offsetX, offsetY };
            } catch (_) {
                return null;
            }
        }

        function fallbackStringsForSource(source) {
            const strings = {};
            const el = source && source.nodeType === 1 ? source : (source && source.parentElement);
            const link = el && el.closest ? el.closest('a[href]') : null;
            if (link && link.href) {
                strings['text/uri-list'] = link.href;
                strings['text/plain'] = link.href;
                return strings;
            }
            if (el && el.tagName === 'IMG' && el.src) {
                strings['text/uri-list'] = el.src;
                strings['text/plain'] = el.src;
                return strings;
            }
            const sel = window.getSelection ? String(window.getSelection()) : '';
            if (sel) {
                strings['text/plain'] = sel;
            }
            return strings;
        }

        function cleanupInPage(dropEffect) {
            if (!inPage) return;
            const state = inPage;
            inPage = null;
            window.removeEventListener('mousemove', onInPageMove, true);
            window.removeEventListener('mouseup', onInPageUp, true);
            window.removeEventListener('keydown', onInPageKeyDown, true);
            window.removeEventListener('blur', onInPageBlur, true);
            window.removeEventListener('selectstart', onInPageSelectStart, true);
            if (state.crossOriginFrame && state.crossOriginFrame.contentWindow) {
                try {
                    state.crossOriginFrame.contentWindow.postMessage({ type: MSG_EXT_LEAVE }, '*');
                } catch (_) {}
            }
            if (state.ghost && state.ghost.el && state.ghost.el.parentNode) {
                state.ghost.el.parentNode.removeChild(state.ghost.el);
            }
            if (document.documentElement) {
                document.documentElement.style.userSelect = state.prevUserSelect;
                document.documentElement.style.webkitUserSelect = state.prevWebkitUserSelect;
                document.documentElement.style.cursor = state.prevCursor;
            }
            const endDt = makeDataTransfer(state.payload, state.effectAllowed, dropEffect || 'none');
            dispatchDragEvent(window, state.source, 'dragend', state.lastX, state.lastY, endDt, null, 0);
        }

        function onInPageSelectStart(e) {
            if (inPage) e.preventDefault();
        }

        function onInPageKeyDown(e) {
            if (!inPage) return;
            if (e.key === 'Escape') {
                e.preventDefault();
                if (inPage.lastTarget) {
                    const leaveDt = makeDataTransfer(inPage.payload, inPage.effectAllowed, 'none');
                    dispatchDragEvent(inPage.lastWin || window, inPage.lastTarget, 'dragleave',
                                      inPage.lastX, inPage.lastY, leaveDt, null, 0);
                }
                cleanupInPage('none');
            }
        }

        function onInPageBlur() {
            if (!inPage) return;
            if (inPage.lastTarget) {
                const leaveDt = makeDataTransfer(inPage.payload, inPage.effectAllowed, 'none');
                dispatchDragEvent(inPage.lastWin || window, inPage.lastTarget, 'dragleave',
                                  inPage.lastX, inPage.lastY, leaveDt, null, 0);
            }
            cleanupInPage('none');
        }

        function onInPageMove(e) {
            if (!inPage) return;
            e.preventDefault();
            const x = e.clientX;
            const y = e.clientY;
            inPage.lastX = x;
            inPage.lastY = y;

            if (inPage.ghost && inPage.ghost.el) {
                inPage.ghost.el.style.transform =
                    `translate3d(${x - inPage.ghost.offsetX}px, ${y - inPage.ghost.offsetY}px, 0)`;
            }

            const dragDt = makeDataTransfer(inPage.payload, inPage.effectAllowed, 'none');
            dispatchDragEvent(window, inPage.source, 'drag', x, y, dragDt, null, 1);

            const hit = resolveTarget(x, y);
            if (hit.crossOriginFrame) {
                if (inPage.lastTarget) {
                    const leaveDt = makeDataTransfer(inPage.payload, inPage.effectAllowed, 'none');
                    dispatchDragEvent(inPage.lastWin || window, inPage.lastTarget, 'dragleave', x, y, leaveDt, null, 1);
                    inPage.lastTarget = null;
                }
                if (inPage.crossOriginFrame && inPage.crossOriginFrame !== hit.crossOriginFrame) {
                    try { inPage.crossOriginFrame.contentWindow.postMessage({ type: MSG_EXT_LEAVE }, '*'); } catch (_) {}
                }
                inPage.crossOriginFrame = hit.crossOriginFrame;
                try {
                    hit.crossOriginFrame.contentWindow.postMessage({
                        type: MSG_EXT_MOVE, x: hit.localX, y: hit.localY, payload: inPage.payload
                    }, '*');
                } catch (_) {}
                return;
            }
            if (inPage.crossOriginFrame) {
                try { inPage.crossOriginFrame.contentWindow.postMessage({ type: MSG_EXT_LEAVE }, '*'); } catch (_) {}
                inPage.crossOriginFrame = null;
            }

            const target = hit.element;
            const win = hit.win || window;
            const prevTarget = inPage.lastTarget;
            const prevWin = inPage.lastWin || window;

            if (target !== prevTarget) {
                if (target) {
                    const enterDt = makeDataTransfer(inPage.payload, inPage.effectAllowed,
                                                     defaultDropEffect(inPage.effectAllowed));
                    dispatchDragEvent(win, target, 'dragenter', hit.x, hit.y, enterDt, prevTarget, 1);
                }
                if (prevTarget) {
                    const leaveDt = makeDataTransfer(inPage.payload, inPage.effectAllowed, 'none');
                    dispatchDragEvent(prevWin, prevTarget, 'dragleave', hit.x, hit.y, leaveDt, target, 1);
                }
                inPage.lastTarget = target;
                inPage.lastWin = win;
            }

            if (target) {
                const overDt = makeDataTransfer(inPage.payload, inPage.effectAllowed,
                                                defaultDropEffect(inPage.effectAllowed));
                const overEv = dispatchDragEvent(win, target, 'dragover', hit.x, hit.y, overDt, null, 1);
                const editable = Boolean(inPage.payload.strings['text/plain']) && isTextInput(target);
                inPage.lastAccepted = Boolean((overEv && overEv.defaultPrevented) || editable);
                inPage.lastDropEffect = overDt.dropEffect && overDt.dropEffect !== 'none'
                    ? overDt.dropEffect
                    : (inPage.lastAccepted ? defaultDropEffect(inPage.effectAllowed) : 'none');
                if (document.documentElement) {
                    document.documentElement.style.cursor = inPage.lastAccepted ? 'grabbing' : 'no-drop';
                }
            } else {
                inPage.lastAccepted = false;
                inPage.lastDropEffect = 'none';
            }
        }

        function onInPageUp(e) {
            if (!inPage) return;
            e.preventDefault();
            const x = e.clientX;
            const y = e.clientY;
            inPage.lastX = x;
            inPage.lastY = y;

            const hit = resolveTarget(x, y);
            if (hit.crossOriginFrame) {
                inPage.crossOriginFrame = null;
                try {
                    hit.crossOriginFrame.contentWindow.postMessage({
                        type: MSG_EXT_DROP, x: hit.localX, y: hit.localY, payload: inPage.payload
                    }, '*');
                } catch (_) {}
                cleanupInPage(defaultDropEffect(inPage.effectAllowed));
                return;
            }
            const target = hit.element;
            const win = hit.win || window;
            let resultEffect = 'none';

            if (target) {
                const overDt = makeDataTransfer(inPage.payload, inPage.effectAllowed,
                                                defaultDropEffect(inPage.effectAllowed));
                const overEv = dispatchDragEvent(win, target, 'dragover', hit.x, hit.y, overDt, null, 0);
                const editable = Boolean(inPage.payload.strings['text/plain']) && isTextInput(target);
                const accepted = Boolean(inPage.lastAccepted || (overEv && overEv.defaultPrevented) || editable);
                if (accepted) {
                    const effect = (overDt.dropEffect && overDt.dropEffect !== 'none')
                        ? overDt.dropEffect
                        : (inPage.lastDropEffect !== 'none' ? inPage.lastDropEffect : defaultDropEffect(inPage.effectAllowed));
                    const dropDt = makeDataTransfer(inPage.payload, inPage.effectAllowed, effect);
                    const dropEv = dispatchDragEvent(win, target, 'drop', hit.x, hit.y, dropDt, null, 0);
                    if (dropEv && !dropEv.defaultPrevented && editable) {
                        insertTextIntoEditable(target, inPage.payload.strings['text/plain']);
                    }
                    resultEffect = (dropDt.dropEffect && dropDt.dropEffect !== 'none') ? dropDt.dropEffect : effect;
                } else {
                    const leaveDt = makeDataTransfer(inPage.payload, inPage.effectAllowed, 'none');
                    dispatchDragEvent(win, target, 'dragleave', hit.x, hit.y, leaveDt, null, 0);
                }
            }
            cleanupInPage(resultEffect);
        }

        function finalizeDragStart(e) {
            if (!enabled || dispatching || e.__virtualHandled || e.defaultPrevented) return;
            e.__virtualHandled = true;

            const strings = {};
            const dt = e.dataTransfer;
            if (dt) {
                const captured = trackedSetData.get(dt);
                if (captured) {
                    for (const [k, v] of captured.entries()) {
                        strings[k] = v;
                    }
                }
                for (const t of Array.from(dt.types || [])) {
                    if (t === 'Files') continue;
                    if (Object.prototype.hasOwnProperty.call(strings, t)) continue;
                    try { strings[t] = dt.getData(t); } catch (_) {}
                }
            }
            const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
            const source = (path && path[0]) || e.target;
            if (Object.keys(strings).length === 0) {
                Object.assign(strings, fallbackStringsForSource(source));
            }
            const effectAllowed = (dt && dt.effectAllowed && dt.effectAllowed !== 'uninitialized')
                ? dt.effectAllowed
                : 'all';

            // Verhindert Apples nativen CoreDrag (der über Ebene 500 nicht ankommt).
            e.preventDefault();

            if (inPage) cleanupInPage('none');
            const rootStyle = document.documentElement ? document.documentElement.style : null;
            inPage = {
                source: source,
                payload: { files: [], strings: strings },
                effectAllowed: effectAllowed,
                ghost: createGhost(source, e.clientX, e.clientY),
                lastTarget: null,
                lastWin: window,
                crossOriginFrame: null,
                lastX: e.clientX,
                lastY: e.clientY,
                lastAccepted: false,
                lastDropEffect: 'none',
                prevUserSelect: rootStyle ? rootStyle.userSelect : '',
                prevWebkitUserSelect: rootStyle ? rootStyle.webkitUserSelect : '',
                prevCursor: rootStyle ? rootStyle.cursor : ''
            };
            if (rootStyle) {
                rootStyle.userSelect = 'none';
                rootStyle.webkitUserSelect = 'none';
                rootStyle.cursor = 'grabbing';
            }
            window.addEventListener('mousemove', onInPageMove, true);
            window.addEventListener('mouseup', onInPageUp, true);
            window.addEventListener('keydown', onInPageKeyDown, true);
            window.addEventListener('blur', onInPageBlur, true);
            window.addEventListener('selectstart', onInPageSelectStart, true);
        }

        window.addEventListener('dragstart', function(e) {
            if (!enabled || dispatching) return;
            let stopped = false;
            const cleanups = [];
            const cleanup = function() {
                while (cleanups.length) {
                    const fn = cleanups.pop();
                    try { fn(); } catch (_) {}
                }
            };
            const finish = function(ev) {
                cleanup();
                finalizeDragStart(ev);
            };
            const path = typeof e.composedPath === 'function' ? e.composedPath() : [];
            for (const node of path) {
                if (!node || node === window || typeof node.addEventListener !== 'function') continue;
                const onStopCapture = function(ev) {
                    if (ev === e && stopped) finish(e);
                };
                const onStopBubble = function(ev) {
                    if (ev === e && stopped) finish(e);
                };
                node.addEventListener('dragstart', onStopCapture, true);
                node.addEventListener('dragstart', onStopBubble, false);
                cleanups.push(function() {
                    node.removeEventListener('dragstart', onStopCapture, true);
                    node.removeEventListener('dragstart', onStopBubble, false);
                });
            }
            const onWinBubble = function(ev) {
                if (ev === e) finish(e);
            };
            window.addEventListener('dragstart', onWinBubble, false);
            cleanups.push(function() { window.removeEventListener('dragstart', onWinBubble, false); });

            const origStop = e.stopPropagation.bind(e);
            const origStopImmediate = e.stopImmediatePropagation.bind(e);
            e.stopPropagation = function() {
                stopped = true;
                return origStop();
            };
            e.stopImmediatePropagation = function() {
                stopped = true;
                finish(e);
                return origStopImmediate();
            };
        }, true);

        // MARK: Externe Drops aus macOS (NSPasteboard.drag -> DOM)

        let externalBadge = null;

        function externalBadgeLabel(payload) {
            const files = (payload && payload.files) || [];
            if (files.length === 1) return files[0].name || 'Datei';
            if (files.length > 1) return files.length + ' Dateien';
            const strings = (payload && payload.strings) || {};
            const text = (strings['text/plain'] || strings['text/uri-list'] || '').trim();
            if (!text) return '';
            return text.length > 36 ? text.slice(0, 35) + '…' : text;
        }

        function updateExternalBadge(x, y, payload) {
            if (!document.body || window.parent !== window) return;
            const label = externalBadgeLabel(payload);
            if (!label) return;
            if (!externalBadge) {
                const el = document.createElement('div');
                el.setAttribute('data-virtual-drag-badge', '1');
                el.style.position = 'fixed';
                el.style.left = '0px';
                el.style.top = '0px';
                el.style.pointerEvents = 'none';
                el.style.zIndex = '2147483647';
                el.style.padding = '5px 10px';
                el.style.borderRadius = '8px';
                el.style.background = 'rgba(28, 28, 30, 0.86)';
                el.style.color = '#ffffff';
                el.style.font = '500 12px/1.3 -apple-system, BlinkMacSystemFont, sans-serif';
                el.style.boxShadow = '0 6px 20px rgba(0, 0, 0, 0.28)';
                el.style.maxWidth = '240px';
                el.style.whiteSpace = 'nowrap';
                el.style.overflow = 'hidden';
                el.style.textOverflow = 'ellipsis';
                document.body.appendChild(el);
                externalBadge = el;
            }
            if (externalBadge.textContent !== label) {
                externalBadge.textContent = label;
            }
            externalBadge.style.transform = `translate3d(${Math.round(x + 14)}px, ${Math.round(y + 14)}px, 0)`;
        }

        function removeExternalBadge() {
            if (externalBadge && externalBadge.parentNode) {
                externalBadge.parentNode.removeChild(externalBadge);
            }
            externalBadge = null;
        }

        function externalLeave() {
            removeExternalBadge();
            if (!external) return;
            const state = external;
            external = null;
            if (state.crossOriginFrame && state.crossOriginFrame.contentWindow) {
                try {
                    state.crossOriginFrame.contentWindow.postMessage({ type: MSG_EXT_LEAVE }, '*');
                } catch (_) {}
            }
            if (state.lastTarget) {
                const dt = makeDataTransfer(state.previewPayload, 'copyMove', 'none');
                dispatchDragEvent(state.lastWin || window, state.lastTarget, 'dragleave',
                                  state.lastX, state.lastY, dt, null, 0);
            }
        }

        function externalMove(x, y, payload) {
            updateExternalBadge(x, y, payload);
            const hit = resolveTarget(x, y);
            if (!external) {
                external = { lastTarget: null, lastWin: window, crossOriginFrame: null,
                             lastX: x, lastY: y, previewPayload: payload };
            }
            external.lastX = x;
            external.lastY = y;
            external.previewPayload = payload;

            if (hit.crossOriginFrame) {
                if (external.lastTarget) {
                    const leaveDt = makeDataTransfer(payload, 'copyMove', 'none');
                    dispatchDragEvent(external.lastWin || window, external.lastTarget, 'dragleave',
                                      x, y, leaveDt, null, 1);
                    external.lastTarget = null;
                }
                if (external.crossOriginFrame && external.crossOriginFrame !== hit.crossOriginFrame) {
                    try { external.crossOriginFrame.contentWindow.postMessage({ type: MSG_EXT_LEAVE }, '*'); } catch (_) {}
                }
                external.crossOriginFrame = hit.crossOriginFrame;
                try {
                    hit.crossOriginFrame.contentWindow.postMessage({
                        type: MSG_EXT_MOVE, x: hit.localX, y: hit.localY, payload: payload
                    }, '*');
                } catch (_) {}
                return;
            }

            if (external.crossOriginFrame) {
                try { external.crossOriginFrame.contentWindow.postMessage({ type: MSG_EXT_LEAVE }, '*'); } catch (_) {}
                external.crossOriginFrame = null;
            }

            const target = hit.element;
            const win = hit.win || window;
            const prevTarget = external.lastTarget;
            const prevWin = external.lastWin || window;

            if (target !== prevTarget) {
                if (target) {
                    const enterDt = makeDataTransfer(payload, 'copyMove', 'copy');
                    dispatchDragEvent(win, target, 'dragenter', hit.x, hit.y, enterDt, prevTarget, 1);
                }
                if (prevTarget) {
                    const leaveDt = makeDataTransfer(payload, 'copyMove', 'none');
                    dispatchDragEvent(prevWin, prevTarget, 'dragleave', hit.x, hit.y, leaveDt, target, 1);
                }
                external.lastTarget = target;
                external.lastWin = win;
            }

            if (target) {
                const overDt = makeDataTransfer(payload, 'copyMove', 'copy');
                dispatchDragEvent(win, target, 'dragover', hit.x, hit.y, overDt, null, 1);
            }
        }

        function externalDrop(x, y, payload) {
            removeExternalBadge();
            const hit = resolveTarget(x, y);
            if (hit.crossOriginFrame) {
                external = null;
                try {
                    hit.crossOriginFrame.contentWindow.postMessage({
                        type: MSG_EXT_DROP, x: hit.localX, y: hit.localY, payload: payload
                    }, '*');
                } catch (_) {}
                return true;
            }

            const target = hit.element;
            const win = hit.win || window;
            const prevTarget = external ? external.lastTarget : null;
            external = null;
            if (!target) return false;

            const dt = makeDataTransfer(payload, 'copyMove', 'copy');
            if (target !== prevTarget) {
                dispatchDragEvent(win, target, 'dragenter', hit.x, hit.y, dt, prevTarget, 0);
            }
            dispatchDragEvent(win, target, 'dragover', hit.x, hit.y, dt, null, 0);
            const dropEv = dispatchDragEvent(win, target, 'drop', hit.x, hit.y, dt, null, 0);

            if (dropEv && !dropEv.defaultPrevented) {
                if (dt.files && dt.files.length > 0) {
                    const fileInput = findBestFileInput(target, dt.files);
                    if (fileInput) {
                        assignFilesToInput(fileInput, dt.files);
                    }
                } else if (payload && payload.strings && payload.strings['text/plain']) {
                    insertTextIntoEditable(target, payload.strings['text/plain']);
                }
            }
            return true;
        }

        function setEnabled(flag) {
            enabled = Boolean(flag);
            if (!enabled && inPage) cleanupInPage('none');
            const frames = document.querySelectorAll ? document.querySelectorAll('iframe, frame') : [];
            for (const frame of frames) {
                try {
                    if (frame.contentWindow) {
                        frame.contentWindow.postMessage({ type: MSG_SET, enabled: enabled }, '*');
                    }
                } catch (_) {}
            }
        }

        window.addEventListener('message', function(e) {
            const data = e.data;
            if (!data || typeof data !== 'object') return;
            if (data.type === MSG_SET) {
                setEnabled(data.enabled);
            } else if (data.type === MSG_QUERY) {
                try {
                    if (e.source && e.source.postMessage) {
                        e.source.postMessage({ type: MSG_SET, enabled: enabled }, '*');
                    }
                } catch (_) {}
            } else if (data.type === MSG_EXT_MOVE) {
                externalMove(data.x, data.y, data.payload);
            } else if (data.type === MSG_EXT_DROP) {
                externalDrop(data.x, data.y, data.payload);
            } else if (data.type === MSG_EXT_LEAVE) {
                externalLeave();
            }
        });

        if (window.parent && window.parent !== window) {
            try { window.parent.postMessage({ type: MSG_QUERY }, '*'); } catch (_) {}
        }

        function onNativeMouseUp() {
            if (!inPage) return;
            if (inPage.lastTarget) {
                const leaveDt = makeDataTransfer(inPage.payload, inPage.effectAllowed, 'none');
                dispatchDragEvent(inPage.lastWin || window, inPage.lastTarget, 'dragleave',
                                  inPage.lastX, inPage.lastY, leaveDt, null, 0);
            }
            cleanupInPage('none');
        }

        window.__virtualDragBridge = {
            setEnabled: setEnabled,
            isEnabled: function() { return enabled; },
            externalMove: externalMove,
            externalDrop: externalDrop,
            externalLeave: externalLeave,
            onNativeMouseUp: onNativeMouseUp
        };
    })();
    """#
}
