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
        var payload = BrowserDragPayload()
        let urls = fileURLs(from: pasteboard)
        var remaining = maxTotalBytes

        for url in urls.prefix(maxFiles) {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            let mime = mimeType(for: url)
            if includeFileData {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= remaining, let data = try? Data(contentsOf: url), data.count <= remaining else {
                    continue
                }
                remaining -= data.count
                payload.files.append(FileItem(name: url.lastPathComponent,
                                              mimeType: mime,
                                              base64: data.base64EncodedString()))
            } else {
                payload.files.append(FileItem(name: url.lastPathComponent,
                                              mimeType: mime,
                                              base64: ""))
            }
        }

        if payload.files.isEmpty {
            if let png = pasteboard.data(forType: .png) {
                if !includeFileData {
                    payload.files.append(FileItem(name: "image.png", mimeType: "image/png", base64: ""))
                } else if png.count <= remaining {
                    payload.files.append(FileItem(name: "image.png", mimeType: "image/png",
                                                  base64: png.base64EncodedString()))
                }
            } else if let jpg = pasteboard.data(forType: jpegType) {
                if !includeFileData {
                    payload.files.append(FileItem(name: "image.jpg", mimeType: "image/jpeg", base64: ""))
                } else if jpg.count <= remaining {
                    payload.files.append(FileItem(name: "image.jpg", mimeType: "image/jpeg",
                                                  base64: jpg.base64EncodedString()))
                }
            } else if let tiff = pasteboard.data(forType: .tiff) {
                if !includeFileData {
                    payload.files.append(FileItem(name: "image.png", mimeType: "image/png", base64: ""))
                } else if let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]),
                          png.count <= remaining {
                    payload.files.append(FileItem(name: "image.png", mimeType: "image/png",
                                                  base64: png.base64EncodedString()))
                }
            }
        }

        if let urlString = pasteboard.string(forType: .URL), !urlString.isEmpty, !urlString.hasPrefix("file://") {
            let trimmed = String(urlString.prefix(maxStringLength))
            payload.strings["text/uri-list"] = trimmed
            if payload.strings["text/plain"] == nil {
                payload.strings["text/plain"] = trimmed
            }
        }
        if let html = pasteboard.string(forType: .html), !html.isEmpty {
            payload.strings["text/html"] = String(html.prefix(maxStringLength))
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            payload.strings["text/plain"] = String(text.prefix(maxStringLength))
        }

        return payload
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
                    dt.items.add(file);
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
                el.value = next;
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
            if (hit.crossOriginFrame) return;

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
            const target = hit.crossOriginFrame ? null : hit.element;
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
                for (const t of Array.from(dt.types || [])) {
                    if (t === 'Files') continue;
                    try { strings[t] = dt.getData(t); } catch (_) {}
                }
            }
            const source = e.target;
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
                const onStop = function(ev) {
                    if (ev === e && stopped) finish(e);
                };
                node.addEventListener('dragstart', onStop, false);
                cleanups.push(function() { node.removeEventListener('dragstart', onStop, false); });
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

        function externalLeave() {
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
                    const fileInput = findFileInput(target);
                    if (fileInput) {
                        try {
                            fileInput.files = dt.files;
                            fileInput.dispatchEvent(new Event('input', { bubbles: true }));
                            fileInput.dispatchEvent(new Event('change', { bubbles: true }));
                        } catch (_) {}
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

        window.__virtualDragBridge = {
            setEnabled: setEnabled,
            isEnabled: function() { return enabled; },
            externalMove: externalMove,
            externalDrop: externalDrop,
            externalLeave: externalLeave
        };
    })();
    """#
}
