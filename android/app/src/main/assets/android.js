// Android: loaded before app.js. Sends the page's `/api/*` requests to the Rust agent through the
// `SunshineNative` bridge (the Windows settings window forwards them over the agent's pipe instead), and tells
// app.js which words to use for this device.
"use strict";

window.SunshineDevice = {
  word: "phone",
  os: "Android",
  agentGone: "Sunshine isn't running. Open it again from your apps.",
  tuningFile: "tuning-android.json",
  logFolder: false,
  accessibility: true,
};

(function () {
  const pending = new Map();
  let next = 1;
  window.__sunshineReply = function (id, text) {
    const done = pending.get(id);
    if (!done) return;
    pending.delete(id);
    done(text);
  };
  const nativeFetch = window.fetch.bind(window);
  window.fetch = function (input, init) {
    const url = typeof input === "string" ? input : input.url;
    const path = new URL(url, location.href).pathname + new URL(url, location.href).search;
    if (!path.startsWith("/api/")) return nativeFetch(input, init);
    const method = (init && init.method) || "GET";
    const body = init && typeof init.body === "string" ? init.body : null;
    return new Promise((resolve, reject) => {
      const id = next++;
      pending.set(id, (text) => {
        let reply;
        try { reply = JSON.parse(text); } catch { reject(new TypeError("bad reply")); return; }
        const empty = reply.status === 204 || reply.status === 205;
        resolve(new Response(empty ? null : JSON.stringify(reply.body), {
          status: reply.status, headers: { "Content-Type": "application/json" },
        }));
      });
      try {
        window.SunshineNative.call(id, method, path.slice(4), body);
      } catch (e) {
        pending.delete(id);
        reject(e);
      }
    });
  };
})();
