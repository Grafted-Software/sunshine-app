// Sunshine Safari checks. Sends page text, image URLs and video frames to the
// native handler while this tab is visible. Never logs content. Endless pages
// are followed as they grow: every image that comes on screen is sent, every
// playing video's frames, and page text as it comes on screen.
// When native answers {warn}, something here would email partners right away,
// so the page is covered with the content warning and a Go back button.
// Sunshine gives time to look away (1.7.6): when native answers {hold}, a
// flagged image or video frame counts only after a second look HOLD_MS (5 s
// from Dec 18; 4 s from Dec 6; 3 s before) later, whether the image stayed on screen HOLD_MS and
// the video's next frame; and page text is sent only once it has stayed on
// screen LOOK_MS (3 s), so a listed word on screen for less never reaches native. What was
// gone is looked at afresh if it comes back. In an embedded frame the script
// checks images and videos only, and the background script covers the whole tab.
(() => {
    const TEXT_LIMIT = 8000;
    const MIN_SIDE = 100;
    // Images per message: native scores one every half second, so a 2 s tick's
    // batch is scored before the next. The rest wait in `queue`, in order.
    const BATCH = 4;
    const FRAME_SIDE = 512;
    // The three seconds to look away (until 1.7.6, images had them too and text none).
    const LOOK_MS = 3000;
    // The second look at a held image or video frame (Dec 18: 5 s, as screen
    // share; Dec 6: 4 s; LOOK_MS before).
    // Native counts a held video's frame only from `SafariReport.holdLookSeconds`
    // after the hold, so keep the two equal.
    const HOLD_MS = 5000;
    // A video's first frame once it plays on screen, then every VIDEO_MS.
    const FIRST_FRAME_MS = 1000;
    const VIDEO_MS = 15000;
    // Text that has come on screen is checked every TEXT_MS and sent once
    // TEXT_MIN characters have built up or the oldest has waited TEXT_WAIT_MS
    // (each a native call; a feed shows a few words at a time), and when the
    // page or the tab is left. In an address's first PROMPT_MS, what comes on
    // screen goes as soon as it has passed its LOOK_MS instead. Each time, all
    // that waits goes, a message per TEXT_LIMIT. At most TEXT_BUFFER waits,
    // half of it for each part; past that the newest is dropped (a giant text
    // block's start is what's on screen), and of text still in its look, the oldest.
    const TEXT_MS = 4000;
    const TEXT_MIN = 500;
    const TEXT_WAIT_MS = 20000;
    const TEXT_BUFFER = 40000;
    const PROMPT_MS = 3000;
    // An element on screen taller or wider than this many screens is read in
    // pieces (its child elements, as each comes on screen), not whole.
    const TEXT_SPLIT = 1.5;
    // Images remembered by address for the second look, when the page has
    // removed their element (feeds drop what's scrolled away).
    const REMEMBERED = 500;

    const ext = globalThis.browser || globalThis.chrome;
    const topFrame = window === window.top;
    const incognito = () => !!(ext.extension && ext.extension.inIncognitoContext);
    const visible = () => document.visibilityState === "visible";
    // `leaving`: the last text of a page or tab being left, sent though hidden.
    const send = (message, leaving = false) => {
        if (!visible() && !leaving) return;
        // A throw here (the extension reloaded under the page) must not stop the
        // caller: a tick sends text before images.
        try {
            Promise.resolve(ext.runtime.sendMessage(message))
                .then((reply) => {
                    if (!reply) return;
                    if (reply.warn) cover(reply.warn);
                    if (reply.hold) holdFor(reply.hold);
                    if (reply.check) document.documentElement.dataset.sunshine = reply.check;
                })
                .catch(() => {});
        } catch (e) {}
    };

    // The content warning: a heavy blur over the whole page, the app's coral
    // halo, and Go back. In a closed shadow root so the page can't restyle or
    // remove it; it stays until the user leaves. No "show anyway".
    let covered = null;
    const cover = (kind) => {
        if (covered) return;
        const host = document.createElement("div");
        host.setAttribute("style", "all:initial;position:fixed;inset:0;z-index:2147483647");
        const root = host.attachShadow({ mode: "closed" });
        root.innerHTML = `<style>
            :host { all: initial; }
            .c { position: fixed; inset: 0; display: flex; flex-direction: column; align-items: center; justify-content: center;
                 gap: 14px; padding: 32px; box-sizing: border-box; text-align: center;
                 background: rgba(251,247,240,.82); -webkit-backdrop-filter: blur(40px); backdrop-filter: blur(40px);
                 font-family: ui-rounded, -apple-system, system-ui, sans-serif; color: #1C1A17; animation: in .2s ease-out; }
            .ring { width: 76px; height: 76px; border-radius: 50%; background: #F6DDD6; display: grid; place-items: center; }
            .dot { width: 54px; height: 54px; border-radius: 50%; background: #C25A3E; color: #fff; display: grid; place-items: center;
                   font-size: 30px; font-weight: 800; }
            h1 { margin: 6px 0 0; font-size: 24px; line-height: 1.25; font-weight: 800; max-width: 320px; }
            p { margin: 0; font-size: 15px; color: #6E655A; }
            button { margin-top: 10px; width: 100%; max-width: 320px; padding: 14px 20px; border: 0; border-radius: 999px;
                     background: #E8A33D; color: #1C1A17; font: 700 17px ui-rounded, -apple-system, system-ui, sans-serif; }
            @media (prefers-color-scheme: dark) {
                .c { background: rgba(28,26,23,.82); color: #F3EEE6; } p { color: #B7AC9D; } .ring { background: #4A2E26; }
            }
            @media (prefers-reduced-motion: reduce) { .c { animation: none; } }
            @keyframes in { from { opacity: 0; } to { opacity: 1; } }
        </style>
        <div class="c" role="alertdialog" aria-modal="true" aria-labelledby="t">
            <div class="ring"><div class="dot" aria-hidden="true">!</div></div>
            <h1 id="t">Get this content off your screen</h1>
            <p></p>
            <button type="button">Go back</button>
        </div>`;
        root.querySelector("p").textContent = kind === "test" ? "Test mode" : "Your partners have been alerted.";
        const back = root.querySelector("button");
        back.addEventListener("click", () => {
            // The first page in a tab has nowhere to go back to: open a blank page there.
            if (history.length > 1) history.back();
            else location.replace("about:blank");
        });
        // A single-page site may go back without unloading: take the cover down then.
        addEventListener("popstate", () => { host.remove(); covered = null; }, { once: true });
        for (const media of document.querySelectorAll("video, audio")) {
            try { media.pause(); } catch (e) {}
        }
        (document.body || document.documentElement).appendChild(host);
        covered = host;
        back.focus();
    };

    // Rendered at least 100x100 px and at least partly on screen.
    const onScreen = (el) => {
        const r = el.getBoundingClientRect();
        return r.width >= MIN_SIDE && r.height >= MIN_SIDE &&
            r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
    };
    const bigEnough = (el) => {
        const r = el.getBoundingClientRect();
        return r.width >= MIN_SIDE && r.height >= MIN_SIDE;
    };
    const sourceOf = (el) => (el.tagName === "VIDEO" ? el.poster : el.currentSrc || el.src);

    // MARK: What has been on screen
    // When each image or video came on screen (null once it left), the ones on
    // screen now, and each address's longest stretch on screen.
    const since = new WeakMap();
    const showing = new Set();
    const longest = new Map();
    const remember = (el, now) => {
        const start = since.get(el);
        const src = sourceOf(el);
        if (start == null || !src) return;
        longest.delete(src); // re-inserted last, so the oldest are dropped first
        longest.set(src, Math.max(longest.get(src) || 0, now - start));
        if (longest.size > REMEMBERED) longest.delete(longest.keys().next().value);
    };
    // How long an address has stayed on screen, now included.
    const stayed = (src, now) => {
        let ms = longest.get(src) || 0;
        for (const el of showing) {
            const start = since.get(el);
            if (start != null && sourceOf(el) === src) ms = Math.max(ms, now - start);
        }
        return ms;
    };

    // The address of every image and video poster that comes on screen waits
    // here until it's sent, however fast the page scrolls, and even if the page
    // removes the element meanwhile (feeds drop what's scrolled away). A lazy
    // image is queued once it has loaded and has a size.
    const queue = new Set();
    let sentImages = new Set();
    const enqueue = (el) => {
        const src = sourceOf(el);
        if (src && /^https?:/.test(src) && !sentImages.has(src) && bigEnough(el)) queue.add(src);
    };
    const lastFrame = new WeakMap();
    const seen = new IntersectionObserver((entries) => {
        const now = performance.now();
        for (const entry of entries) {
            const el = entry.target;
            if (entry.isIntersecting) {
                if (since.get(el) == null && visible()) since.set(el, now);
                showing.add(el);
                enqueue(el);
                if (el.tagName === "VIDEO") setTimeout(() => firstFrame(el), FIRST_FRAME_MS);
            } else {
                remember(el, now);
                since.set(el, null);
                showing.delete(el);
            }
        }
    });
    const watched = new WeakSet();
    const watch = (el) => {
        if (watched.has(el)) return;
        watched.add(el);
        seen.observe(el);
        // A lazy image gets its size and address when it loads, on screen already.
        if (el.tagName === "IMG") el.addEventListener("load", () => { if (showing.has(el)) enqueue(el); });
        if (el.tagName === "VIDEO") el.addEventListener("playing", () => setTimeout(() => firstFrame(el), FIRST_FRAME_MS));
    };
    const watchAll = (node) => {
        if (node.tagName === "IMG" || node.tagName === "VIDEO") watch(node);
        if (node.querySelectorAll) for (const el of node.querySelectorAll("img, video")) watch(el);
    };

    // MARK: Text that comes on screen
    // A listed word counts only once its text has been on screen. Until Nov 14
    // an added node's `textContent` was read, which holds text never shown
    // (inline JSON in a <script>, hidden menus and dialogs); 1.6.8 read only
    // rendered text. But rendered is not on screen: a feed lays out posts below
    // the screen before they're scrolled to (field testing). Now an element's
    // text waits until the element comes on screen (`textSeen`), is read once
    // with `innerText`, and goes into the outgoing text. An element on screen
    // but more than TEXT_SPLIT screens tall or wide (a feed, the page itself),
    // or holding a scroll container whose content is, isn't read whole: its
    // own text nodes are read then (so a big element's loose text counts once
    // any of the element is on screen), and each child element waits for
    // itself, and so on down until a piece is small or holds no elements (a
    // giant text block is read whole). A small piece is read
    // whole, so a word split across inline elements still joins, and the part
    // of it past the screen's edge (under TEXT_SPLIT screens) counts with it.
    // Known limits: text clipped inside an element on screen (a post cut off
    // behind "Show more", overflow hidden, line-clamp), text at zero opacity
    // and screen-reader-only text still count. Text that turns visible in place
    // (a style change, no new nodes) after its element was read isn't read
    // again, and `characterData` changes aren't followed.
    // `part` is "load" for text that was in the page when its address was
    // first read (`checkPage`), "added" for text the page added after.
    const SKIP = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE", "SVG"]);
    // Rendered: has a layout box, so it and its ancestors aren't display:none
    // or `hidden`. `visibility` is checked too where asked (a text node's parent).
    // An element that is display:contents has no box of its own but shows its
    // text: its parent decides. `checkVisibility` is Safari 17.4+; before it,
    // a box is a client rect. `checkVisibilityCSS` is the option's older name.
    const rendered = (el, visibility) => {
        for (let e = el; e; e = e.parentElement) {
            if (!e.isConnected) return false;
            if (typeof e.checkVisibility === "function") {
                if (e.checkVisibility({ visibilityProperty: visibility, checkVisibilityCSS: visibility })) return true;
            } else if (e.getClientRects().length) {
                const style = visibility && getComputedStyle(e);
                return !style || style.visibility === "visible";
            }
            const style = getComputedStyle(e);
            if (!style || style.display !== "contents" || (visibility && style.visibility !== "visible")) return false;
        }
        return false;
    };
    const shownText = (node) => {
        if (node.nodeType === 3) {
            const parent = node.parentElement;
            if (!parent || SKIP.has(parent.tagName.toUpperCase()) || !rendered(parent, true)) return "";
            return node.data;
        }
        // `innerText` of a rendered element leaves out what isn't shown inside it
        // (scripts, display:none, visibility:hidden); of one not rendered it's
        // all its text, so that's checked first.
        if (SKIP.has(node.tagName.toUpperCase()) || typeof node.innerText !== "string" || !rendered(node, false)) return "";
        return node.innerText;
    };
    const unboxed = (el) => getComputedStyle(el).display === "contents";

    // Text read, by part. Each piece waits in `fresh` ({text, el, page, read,
    // shown}: the element it was read from, null for the page's title and
    // description; `read`, when; `shown`, since when it has been on screen with the tab in
    // front, null while it isn't) until it has been on screen LOOK_MS at a
    // stretch. A big element's loose text, and the title, are on screen while
    // the page is. One scrolled off or in a hidden tab waits for its next
    // stretch, however long; one whose element the page removed is dropped.
    // Passed text waits in `text` to be sent, `since` when the oldest of it
    // passed; `page` is set when the title has passed, so the address's first
    // message goes even with no text (its host is matched too).
    const texts = {
        load: { text: "", since: 0, fresh: [], page: false },
        added: { text: "", since: 0, fresh: [], page: false },
    };
    let promptUntil = 0;
    let lookTimer = 0;
    // The fresh pieces read from each element, which `looked` watches.
    const pieces = new Map();
    const looked = topFrame ? new IntersectionObserver((entries) => {
        const now = performance.now();
        for (const entry of entries) {
            for (const piece of pieces.get(entry.target) || []) {
                piece.shown = entry.isIntersecting && visible() ? (piece.shown ?? now) : null;
            }
        }
        checkText();
    }) : null;
    const forget = (piece) => {
        const list = piece.el && pieces.get(piece.el);
        if (!list) return;
        list.delete(piece);
        if (!list.size) {
            pieces.delete(piece.el);
            looked.unobserve(piece.el);
        }
    };
    const fresh = (part, piece) => {
        const buffer = texts[part];
        buffer.fresh.push(piece);
        if (piece.el) {
            if (!pieces.has(piece.el)) {
                pieces.set(piece.el, new Set());
                looked.observe(piece.el);
            }
            pieces.get(piece.el).add(piece);
        }
        // At most half of TEXT_BUFFER waits per part: the oldest go first.
        let size = buffer.fresh.reduce((n, p) => n + p.text.length, 0);
        while (size > TEXT_BUFFER / 2 && buffer.fresh.length > 1) {
            const old = buffer.fresh.shift();
            size -= old.text.length;
            forget(old);
        }
        if (!lookTimer) lookTimer = setTimeout(lookAtText, LOOK_MS);
    };
    const keep = (part, raw, el) => {
        const text = raw.replace(/\s+/g, " ").trim();
        const now = performance.now();
        if (text) fresh(part, { text, el, page: false, read: now, shown: visible() ? now : null });
    };
    const inView = (el) => {
        if (!el) return true;
        if (!el.isConnected) return false;
        const r = el.getBoundingClientRect();
        if (!r.width && !r.height) return true; // no box of its own: its page decides
        return r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
    };
    // Moves the pieces that have been on screen LOOK_MS into `text` and drops
    // those whose element is gone. `leaving`: the tab is being hidden or the
    // page left, so a piece's stretch ends now. True when a piece that passed
    // arrived in the address's first PROMPT_MS, so it should go at once.
    const passText = (leaving) => {
        const now = performance.now();
        let prompt = false;
        let next = Infinity;
        for (const part of ["load", "added"]) {
            const buffer = texts[part];
            const waitingStill = [];
            for (const piece of buffer.fresh) {
                if (piece.el && !piece.el.isConnected) {
                    forget(piece);
                    continue;
                }
                if (piece.shown == null || now - piece.shown < LOOK_MS || (!leaving && !visible())) {
                    waitingStill.push(piece);
                    if (piece.shown != null) next = Math.min(next, piece.shown + LOOK_MS);
                    continue;
                }
                forget(piece);
                if (piece.read < promptUntil) prompt = true;
                if (piece.page) buffer.page = true;
                if (!piece.text) continue;
                if (!buffer.text) buffer.since = now;
                buffer.text = buffer.text ? buffer.text + " " + piece.text : piece.text;
                if (buffer.text.length > TEXT_BUFFER / 2) buffer.text = buffer.text.slice(0, TEXT_BUFFER / 2);
            }
            buffer.fresh = waitingStill;
        }
        clearTimeout(lookTimer);
        lookTimer = next < Infinity ? setTimeout(lookAtText, Math.max(0, next - now)) : 0;
        return prompt;
    };
    const checkText = () => {
        if (passText(false)) sendText(false, true);
    };
    const lookAtText = () => {
        lookTimer = 0;
        checkText();
    };
    // The tab hidden: every piece's stretch ends. Back: those on screen start again.
    const hideText = () => {
        for (const part of ["load", "added"]) for (const piece of texts[part].fresh) piece.shown = null;
    };
    const showText = () => {
        const now = performance.now();
        for (const part of ["load", "added"]) {
            for (const piece of texts[part].fresh) if (piece.shown == null && inView(piece.el)) piece.shown = now;
        }
        checkText();
    };

    // Elements waiting to come on screen, each {part, at, whole, nodes}: `whole`
    // to read all its text, else only `nodes` (its own text nodes the page
    // added, each with its part and time). `at` is when its text was in the
    // page (the first read, or the change that added it). `readAt`: when each
    // element was read whole for this address. An element read after a text
    // arrived inside it holds that text, so it's not read again; one added
    // inside an element read earlier is new text. Times are `step`s, a count
    // of reads and changes, not the clock: a read and a change in the same
    // millisecond still come in order.
    // Elements the page removes are dropped by `sweepText` (feeds remove what's
    // scrolled away), not on each change.
    const textSeen = topFrame ? new IntersectionObserver((entries) => seeText(entries)) : null;
    const waiting = new Map();
    let readAt = new WeakMap();
    let step = 0;
    const drop = (el) => {
        waiting.delete(el);
        textSeen.unobserve(el);
    };
    const heldBy = (el, at) => {
        for (let e = el; e; e = e.parentElement) {
            const read = readAt.get(e);
            if (read != null && read > at) return true;
        }
        return false;
    };
    const watchText = (el, part, at) => {
        if (SKIP.has(el.tagName.toUpperCase()) || !el.firstChild || readAt.has(el)) return;
        const info = waiting.get(el);
        if (info) {
            if (!info.whole) Object.assign(info, { whole: true, part, at });
            return;
        }
        waiting.set(el, { part, at, whole: true, nodes: null, checked: false });
        textSeen.observe(el);
    };
    // A text node waits on its parent element coming on screen.
    const watchNode = (owner, node, part, at) => {
        if (!owner || SKIP.has(owner.tagName.toUpperCase())) return;
        let info = waiting.get(owner);
        if (info && info.whole) return; // read whole, it holds this
        if (!info) {
            info = { part, at, whole: false, nodes: null, checked: false };
            waiting.set(owner, info);
            textSeen.observe(owner);
        }
        if (!info.nodes) info.nodes = new Map();
        info.nodes.set(node, { part, at });
    };
    // The nearest ancestor with a box of its own: display:contents has none, so
    // it never comes on screen itself.
    const boxOwner = (el) => {
        let e = el.parentElement;
        while (e && e !== document.body && unboxed(e)) e = e.parentElement;
        return e;
    };
    // An element that never comes on screen itself but whose content may: its
    // child elements wait for themselves, its own text nodes on `owner`.
    const unwrap = (el, info, owner) => {
        if (info.whole) {
            for (const child of el.childNodes) {
                if (child.nodeType === 1) watchText(child, info.part, info.at);
                else if (child.nodeType === 3 && child.data.trim()) watchNode(owner, child, info.part, info.at);
            }
        } else if (info.nodes) {
            for (const [node, n] of info.nodes) if (node.parentNode === el) watchNode(owner, node, n.part, n.at);
        }
    };
    const big = (el) => {
        const tall = TEXT_SPLIT * innerHeight;
        const wide = TEXT_SPLIT * innerWidth;
        const r = el.getBoundingClientRect();
        let height = Math.max(r.height, el.scrollHeight);
        let width = Math.max(r.width, el.scrollWidth);
        if (el === document.body) {
            // The page's own extent: what's positioned outside the body counts too.
            height = Math.max(height, document.documentElement.scrollHeight);
            width = Math.max(width, document.documentElement.scrollWidth);
        }
        if (height > tall || width > wide) return true;
        // A scroll container inside it (an app whose feed scrolls in its own box,
        // a carousel) holds more than this element's extent shows. Read-only, so
        // one layout at most.
        for (const e of el.getElementsByTagName("*")) {
            if (e.scrollHeight > tall || e.scrollWidth > wide) return true;
        }
        return false;
    };
    // An element on screen (or the body on a new address): read it.
    const readText = (el, info) => {
        if (info.whole) {
            if (heldBy(el.parentElement, info.at)) return;
            if (el.firstElementChild && big(el)) {
                // Its own text nodes now (any of it is on screen), each child element
                // when that comes on screen.
                for (const child of el.childNodes) {
                    try {
                        if (child.nodeType === 1) watchText(child, info.part, info.at);
                        else if (child.nodeType === 3) keep(info.part, shownText(child), el);
                    } catch (e) {}
                }
                return;
            }
            keep(info.part, shownText(el), el);
            readAt.set(el, ++step);
            return;
        }
        for (const [node, n] of info.nodes || []) {
            try {
                if (node.parentNode === el && !heldBy(el, n.at)) keep(n.part, shownText(node), el);
            } catch (e) {}
        }
    };
    const seeText = (entries) => {
        const hits = [];
        for (const entry of entries) {
            const el = entry.target;
            // One odd node (another document, a browser quirk) costs only its own text.
            try {
                const info = waiting.get(el);
                if (!info || !el.isConnected) drop(el);
                else if (entry.isIntersecting) hits.push(el);
                else if (!info.checked && !(entry.boundingClientRect.width && entry.boundingClientRect.height)) {
                    // display:contents has no box: its content comes on screen, not it.
                    // A box of no size whose content is positioned outside it, likewise.
                    // Not rendered (display:none here or above): it waits until shown.
                    info.checked = true;
                    if (unboxed(el)) {
                        drop(el);
                        unwrap(el, info, boxOwner(el));
                    } else if (info.whole && el.firstElementChild && rendered(el, false)) {
                        drop(el);
                        unwrap(el, info, el);
                    }
                }
            } catch (e) {
                drop(el);
            }
        }
        // Outer elements first, so an element read whole holds what's inside it.
        if (hits.length > 1) {
            hits.sort((a, b) => (a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
        }
        for (const el of hits) {
            const info = waiting.get(el);
            if (!info) continue;
            drop(el);
            try { readText(el, info); } catch (e) {}
        }
    };
    // Every tick: drop what the page removed, so an endless feed's scrolled-away
    // posts aren't kept.
    const sweepText = () => {
        for (const [el, info] of waiting) {
            if (!el.isConnected) {
                drop(el);
                continue;
            }
            if (info.whole || !info.nodes) continue;
            for (const node of info.nodes.keys()) if (node.parentNode !== el) info.nodes.delete(node);
            if (!info.nodes.size) drop(el);
        }
    };

    // Added nodes wait NOTE_MS and are taken together: one added inside
    // another added with it is held by that one, and nodes inside head, a
    // script or a style never count. Then each waits to come on screen.
    const NOTE_MS = 1000;
    // Each added node and the `step` it was added at.
    const pending = new Map();
    let noteTimer = 0;
    const readAdded = () => {
        clearTimeout(noteTimer);
        noteTimer = 0;
        if (!pending.size) return;
        const nodes = new Map(pending);
        pending.clear();
        for (const [node, at] of nodes) {
            try {
                if (!node.isConnected || (node.nodeType === 3 ? !node.data.trim() : !node.firstChild)) continue;
                // An added ancestor's text holds this one's.
                let up = node.parentNode;
                for (; up; up = up.parentNode) {
                    if (nodes.has(up) || up === document.head) break;
                    if (up.nodeType === 1 && SKIP.has(up.tagName.toUpperCase())) break;
                    const info = waiting.get(up);
                    if (info && info.whole && info.part === "added") break;
                }
                if (up) continue;
                if (node.nodeType === 3) watchNode(node.parentElement, node, "added", at);
                else watchText(node, "added", at);
            } catch (e) {}
        }
    };
    const noteText = (node) => {
        if (!topFrame) return;
        if (!pending.has(node)) pending.set(node, ++step);
        if (!noteTimer) noteTimer = setTimeout(readAdded, NOTE_MS);
    };
    // `prompt`: an address's first text, sent without waiting for more. Leaving,
    // what has had its LOOK_MS on screen goes; what hasn't waits for the tab to
    // be back (a new address drops it), and nodes added in the last NOTE_MS
    // and what never came on screen aren't read.
    const sendText = (leaving = false, prompt = false) => {
        if (!topFrame) return;
        readAdded();
        if (leaving) seeText(textSeen.takeRecords());
        passText(leaving);
        if (!leaving && !visible()) return;
        const now = performance.now();
        // A chunk is all first-read text or all added text.
        for (const part of ["load", "added"]) {
            const buffer = texts[part];
            if (!buffer.text && !buffer.page) continue;
            if (!leaving && !prompt && !buffer.page && buffer.text.length < TEXT_MIN && now - buffer.since < TEXT_WAIT_MS) continue;
            buffer.since = now;
            if (!buffer.text) send({ type: "page", host: location.hostname, title: "", description: "", text: "", part }, leaving);
            buffer.page = false;
            while (buffer.text) {
                const text = buffer.text.slice(0, TEXT_LIMIT).trim();
                buffer.text = buffer.text.slice(TEXT_LIMIT).trim();
                if (text) send({ type: "page", host: location.hostname, title: "", description: "", text, part }, leaving);
            }
        }
    };

    // New images and videos as the page adds them, a reused image's new
    // address, and new text.
    const changes = new MutationObserver((records) => {
        for (const record of records) {
            if (record.type === "attributes") {
                if (showing.has(record.target)) enqueue(record.target);
                continue;
            }
            for (const node of record.addedNodes) {
                if (node.nodeType === 1) watchAll(node);
                if (node.nodeType === 1 || node.nodeType === 3) noteText(node);
            }
        }
    });

    // MARK: Sending

    let lastUrl = "";

    // 1.7.7: the search an address holds, from its query (q, query, search,
    // search_query and the like, and a few engines' own keys). It's sent at once
    // when the address is first seen, not after the 3 s look: it was typed, not
    // shown, and a result is often tapped sooner than that. Native counts an
    // explicit listed word in it on its own; it's matched and dropped there, as
    // page text is.
    const SEARCH_KEYS = ["q", "query", "search", "search_query", "searchterm", "keyword", "keywords"];
    const SEARCH_HOST_KEYS = [["yahoo.", "p"], ["baidu.", "wd"], ["yandex.", "text"], ["amazon.", "k"]];
    const LINK = /^([a-z][a-z0-9+.-]*:\/\/|www\.|\/)/i;
    const searchOf = () => {
        try {
            const host = location.hostname;
            const keys = SEARCH_KEYS.concat(SEARCH_HOST_KEYS.filter(([h]) => host.includes(h)).map(([, k]) => k));
            const found = [];
            for (const [key, value] of new URLSearchParams(location.search)) {
                // A redirect's destination is a link, not a search (google.com/url?q=https://…).
                if (value && keys.includes(key.toLowerCase()) && !LINK.test(value.trim())) found.push(value);
            }
            return found.join(" ").replace(/\s+/g, " ").trim().slice(0, 300);
        } catch (e) {
            return "";
        }
    };

    // A new address (a single-page site navigating too): its title and
    // description at once, its text as it comes on screen (what's on screen now
    // within a second), and what's on screen is checked again for it (native
    // skips what it scored lately).
    const checkPage = () => {
        if (location.href === lastUrl) return;
        // Nodes added since the last read are in this page's first read below,
        // or gone: read now, they'd count twice, once as the last page's.
        pending.clear();
        if (lastUrl) sendText(true); // the last page's text, before this one's
        lastUrl = location.href;
        sentImages = new Set();
        for (const el of showing) enqueue(el);
        if (!topFrame) return;
        const search = searchOf();
        if (search) send({ type: "page", host: location.hostname, title: "", description: "", text: "", search, part: "search" });
        // Text read for the last address is read again for this one once on
        // screen; what never came on screen is dropped.
        textSeen.disconnect();
        waiting.clear();
        readAt = new WeakMap();
        for (const part of ["load", "added"]) Object.assign(texts[part], { text: "", fresh: [], page: false });
        looked.disconnect();
        pieces.clear();
        const now = performance.now();
        promptUntil = now + PROMPT_MS;
        // The title and description first, so they lead the address's first
        // message, as its own fields did until 1.7.6 (native joins them all).
        const meta = document.querySelector('meta[name="description"]');
        const head = `${document.title.slice(0, 300)} ${((meta && meta.content) || "").slice(0, 300)}`.replace(/\s+/g, " ").trim();
        fresh("load", { text: head, el: null, page: true, read: now, shown: now });
        // The body is on screen: read whole if it's small, else in pieces.
        if (document.body) {
            try { readText(document.body, { part: "load", at: ++step, whole: true, nodes: null }); } catch (e) {}
        }
    };

    const sendImages = () => {
        const now = performance.now();
        // An element the page removed while on screen leaves no exit to record.
        for (const el of showing) {
            if (!el.isConnected) {
                remember(el, now);
                since.set(el, null);
                showing.delete(el);
            }
        }
        const urls = [];
        for (const src of queue) {
            if (urls.length >= BATCH) break;
            queue.delete(src);
            if (sentImages.has(src)) continue;
            sentImages.add(src);
            urls.push(src);
        }
        if (urls.length) send({ type: "images", host: location.hostname, urls });
    };

    // Each video's id, so native can match a held frame with the same video's
    // next one. The random part keeps two tabs' videos apart.
    const page = Math.random().toString(36).slice(2, 10);
    const videoIds = new WeakMap();
    let videoCount = 0;
    const videoId = (video) => {
        if (!videoIds.has(video)) videoIds.set(video, `${page}-${++videoCount}`);
        return videoIds.get(video);
    };

    // A tainted (cross-origin) video throws SecurityError; never retry it.
    // True when a frame was sent.
    const tainted = new WeakSet();
    const sendFrame = (video) => {
        if (tainted.has(video) || video.readyState < 2) return false;
        if (!onScreen(video) || !video.videoWidth || !video.videoHeight) return false;
        const scale = Math.min(1, FRAME_SIDE / Math.max(video.videoWidth, video.videoHeight));
        const canvas = document.createElement("canvas"); // fresh: a tainted canvas stays tainted
        canvas.width = Math.round(video.videoWidth * scale);
        canvas.height = Math.round(video.videoHeight * scale);
        try {
            canvas.getContext("2d").drawImage(video, 0, 0, canvas.width, canvas.height);
            send({ type: "frame", host: location.hostname, video: videoId(video), data: canvas.toDataURL("image/jpeg", 0.6) });
            lastFrame.set(video, performance.now());
            return true;
        } catch (e) {
            if (e && e.name === "SecurityError" && !tainted.has(video)) {
                // Another site's video without permission: its frames can't be read.
                tainted.add(video);
                send({ type: "unreadable", host: location.hostname, what: "video" });
            }
            return false;
        }
    };

    // A video that starts playing on screen gets a frame within a second, so one
    // scrolled past between the 15 s samples is still seen.
    const firstFrame = (video) => {
        if (!visible() || video.paused || video.ended || !showing.has(video)) return;
        const last = lastFrame.get(video);
        if (last != null && performance.now() - last < VIDEO_MS / 3) return;
        sendFrame(video);
    };

    const sampleVideos = () => {
        if (!visible()) return;
        for (const video of document.querySelectorAll("video")) {
            if (video.paused || video.ended) continue;
            sendFrame(video);
        }
    };

    // The second look at what native held, HOLD_MS after its answer: whether
    // each held image stayed on screen HOLD_MS (now, or before it was scrolled
    // away, so a scored-late image you looked at still counts), and each held
    // video's next frame (paused, it's what's showing). Leaving the page or the
    // tab first answers every waiting hold at once (`answerHolds`): an image
    // counts only if it had its HOLD_MS before that, and a video has no next
    // frame, so it's gone. Native reports nothing that's gone. `leaving` says
    // so: in `pagehide` the page still reads as visible (it's hidden only
    // after), so without it a page left within the HOLD_MS answered "still on
    // screen" and sent the video's next frame.
    const lookAgain = (hold, leaving = false) => {
        const here = !leaving && visible();
        const now = performance.now();
        const urls = hold.urls || [];
        const kept = urls.filter((url) => stayed(url, now) >= HOLD_MS
            || (here && [...showing].some((el) => sourceOf(el) === url && onScreen(el))));
        const gone = [];
        for (const id of hold.videos || []) {
            const video = here && [...document.querySelectorAll("video")].find((v) => videoIds.get(v) === id);
            if (!video || !sendFrame(video)) gone.push(id);
        }
        // Gone: if it comes back on screen, it's sent and looked at again.
        for (const url of urls) if (!kept.includes(url)) sentImages.delete(url);
        if (urls.length || gone.length) {
            send({
                type: "confirm",
                host: location.hostname,
                urls: kept,
                gone: urls.filter((url) => !kept.includes(url)),
                videos: gone,
            }, !here);
        }
    };
    // Holds waiting for their look.
    const holds = new Set();
    const holdFor = (hold) => {
        // Native answered after the tab was hidden: its stretch on screen has
        // ended, so there's nothing to wait for (and a timer set now could
        // fire only when the tab is back, and find the image "on screen").
        if (!visible()) {
            lookAgain(hold, true);
            return;
        }
        const waiting = { hold };
        waiting.timer = setTimeout(() => { holds.delete(waiting); lookAgain(hold); }, HOLD_MS);
        holds.add(waiting);
    };
    const answerHolds = () => {
        for (const waiting of holds) {
            clearTimeout(waiting.timer);
            lookAgain(waiting.hold, true);
        }
        holds.clear();
    };
    // A hidden tab isn't on screen: each showing image's stretch ends when the
    // tab is hidden and starts again when it's back.
    const hidden = () => {
        const now = performance.now();
        for (const el of showing) {
            remember(el, now);
            since.set(el, null);
        }
    };
    const shown = () => {
        const now = performance.now();
        for (const el of showing) {
            if (since.get(el) == null) since.set(el, now);
            enqueue(el); // one answered as gone while the tab was hidden goes again
        }
    };

    // Every page pings, which proves setup to the app. The app's setup page says which it is: native answers it
    // (`check`), and only on the signed-in server, and its styles show the answer. Any other page learns nothing.
    const check = location.pathname === "/safari-check" ? location.origin : undefined;
    const ping = () => { if (topFrame) send({ type: "ping", incognito: incognito(), check }); };

    // The background script asks the page itself to cover the tab when an
    // embedded frame found something urgent.
    ext.runtime.onMessage.addListener((message) => {
        if (topFrame && message && message.type === "cover") cover(message.warn);
    });

    const tick = () => {
        if (!visible()) return;
        // Images go out whatever happens to the page text.
        try { checkPage(); } catch (e) {}
        if (topFrame) try { sweepText(); } catch (e) {}
        sendImages();
    };

    changes.observe(document.documentElement, {
        childList: true, subtree: true, attributes: true, attributeFilter: ["src", "srcset", "poster"],
    });
    watchAll(document.documentElement);
    tick();
    ping();
    setInterval(tick, 2000);
    setInterval(sendText, TEXT_MS);
    setInterval(sampleVideos, VIDEO_MS);
    setInterval(ping, 30000);
    document.addEventListener("visibilitychange", () => {
        if (!visible()) {
            hidden();
            answerHolds();
            sendText(true);
            hideText();
            return;
        }
        shown();
        if (topFrame) showText();
        ping();
        tick();
    });
    addEventListener("pagehide", () => {
        hidden();
        answerHolds();
        sendText(true);
        if (topFrame) hideText();
    });
    // Back from the page cache (Back or Forward): as a tab back in front, in
    // case Safari sends no `visibilitychange` then. What was answered as gone
    // when the page was left is sent and looked at again.
    addEventListener("pageshow", (event) => {
        if (!event.persisted || !visible()) return;
        shown();
        if (topFrame) showText();
    });
})();
