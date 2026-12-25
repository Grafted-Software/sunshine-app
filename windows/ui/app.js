// Sunshine settings window, laid out like the iOS app: Home (monitoring, partners, the sync line, a verse) with Reports,
// Settings, Diagnostics, Console log and Developer pages behind it, and the same onboarding. It holds no state of its own:
// everything comes from the agent through /api (src/win/local_api.rs). Server data is only ever placed as text.
"use strict";

const app = document.getElementById("app");
// The device's own words. Windows by default; Android's shell sets `window.SunshineDevice` (android/app/src/main/
// assets/android.js) before this file loads.
const DEVICE = Object.assign({
  word: "PC",
  os: "Windows",
  agentGone: "Sunshine isn't running. Open it from the Start menu.",
  tuningFile: "tuning-windows.json",
  logFolder: true,
  // Android: monitoring is an accessibility service the user turns on, with its own onboarding page.
  accessibility: false,
}, window.SunshineDevice || {});

// MARK: - Helpers

function h(tag, attrs, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else if (k === "class") el.className = v;
    else el.setAttribute(k, v === true ? "" : v);
  }
  for (const c of children.flat(Infinity)) {
    if (c === null || c === undefined || c === false) continue;
    el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return el;
}

// Line icons (stroke paths on a 24-unit grid), standing in for the iOS SF Symbols.
const ICONS = {
  gear: ["M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z", "c12,12,3"],
  back: ["M15 18l-6-6 6-6"],
  chevron: ["M9 18l6-6-6-6"],
  info: ["c12,12,10", "M12 16v-4", "M12 8h.01"],
  alert: ["c12,12,10", "M12 8v4", "M12 16h.01"],
  trash: ["M3 6h18", "M8 6V4h8v2", "M19 6l-1 14H6L5 6", "M10 11v6", "M14 11v6"],
  people: ["c9,7,4", "M3 21v-2a4 4 0 0 1 4-4h4a4 4 0 0 1 4 4v2", "M16 3.13a4 4 0 0 1 0 7.75", "M21 21v-2a4 4 0 0 0-3-3.85"],
  monitor: ["r2,3,20,14,2", "M8 21h8", "M12 17v4"],
  sun: ["c12,12,4", "M12 2v2", "M12 20v2", "M4.93 4.93l1.41 1.41", "M17.66 17.66l1.41 1.41", "M2 12h2", "M20 12h2", "M6.34 17.66l-1.41 1.41", "M19.07 4.93l-1.41 1.41"],
  eye: ["M2 12s3-7 10-7 10 7 10 7-3 7-10 7-10-7-10-7z", "c12,12,3"],
  lock: ["r3,11,18,11,2", "M7 11V7a5 5 0 0 1 10 0v4"],
  send: ["M22 2L11 13", "M22 2l-7 20-4-9-9-4 20-7z"],
  mail: ["r2,4,20,16,2", "M22 7l-8.97 5.7a1.94 1.94 0 0 1-2.06 0L2 7"],
  pulse: ["M22 12h-4l-3 9L9 3l-3 9H2"],
  wrench: ["M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94l-3.76 3.76z"],
  sliders: ["M4 21v-7", "M4 10V3", "M12 21v-9", "M12 8V3", "M20 21v-5", "M20 12V3", "M1 14h6", "M9 8h6", "M17 16h6"],
  layers: ["M12 2L2 7l10 5 10-5-10-5z", "M2 17l10 5 10-5", "M2 12l10 5 10-5"],
  box: ["M21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16z", "M3.27 6.96L12 12.01l8.73-5.05", "M12 22.08V12"],
  sync: ["M21 12a9 9 0 1 1-3-6.7L21 8", "M21 3v5h-5"],
  flask: ["M9 3h6", "M10 3v6l-5 9a2 2 0 0 0 1.7 3h10.6a2 2 0 0 0 1.7-3l-5-9V3"],
  doc: ["M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z", "M14 2v6h6", "M16 13H8", "M16 17H8", "M10 9H8"],
  server: ["r2,2,20,8,2", "r2,14,20,8,2", "M6 6h.01", "M6 18h.01"],
  check: ["M20 6L9 17l-5-5"],
};

function icon(name) {
  const NS = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(NS, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("class", "icon");
  svg.setAttribute("aria-hidden", "true");
  for (const d of ICONS[name] || []) {
    let el;
    if (d.startsWith("c")) {
      const [cx, cy, r] = d.slice(1).split(",");
      el = document.createElementNS(NS, "circle");
      el.setAttribute("cx", cx); el.setAttribute("cy", cy); el.setAttribute("r", r);
    } else if (d.startsWith("r")) {
      const [x, y, w, hgt, rx] = d.slice(1).split(",");
      el = document.createElementNS(NS, "rect");
      el.setAttribute("x", x); el.setAttribute("y", y); el.setAttribute("width", w); el.setAttribute("height", hgt); el.setAttribute("rx", rx);
    } else {
      el = document.createElementNS(NS, "path");
      el.setAttribute("d", d);
    }
    svg.append(el);
  }
  return svg;
}

class ApiError extends Error {
  constructor(status, code) { super(code || String(status)); this.status = status; this.code = code; }
}

async function api(method, path, body) {
  let res;
  try {
    res = await fetch("/api" + path, {
      method,
      headers: body === undefined ? {} : { "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch {
    throw new ApiError(0, "agent");
  }
  const data = res.status === 204 ? null : await res.json().catch(() => null);
  if (!res.ok) throw new ApiError(res.status, data && data.error);
  return data;
}

// The iOS ErrorCopy wording. A 401 only means "wrong password" on the sign-in form; anywhere else it means this PC's
// sign-in was revoked (removed from another device).
function message(e, signingIn) {
  const code = e && e.code;
  if (code === "unauthorized" && !signingIn) return `This ${DEVICE.word} was signed out. Sign in again to keep monitoring.`;
  const byCode = {
    agent: DEVICE.agentGone,
    offline: "Can't reach the server. Check your connection and try again.",
    unauthorized: "That username and password don't match. Please try again.",
    signup_closed: "This server isn't taking new accounts. Ask its owner, or sign in instead.",
    username_taken: "That username is taken. Please try another one.",
    too_many_devices: "Your account is on as many devices as it can be. Remove one in Settings → Devices on another device, then try again.",
    too_many_partners: "You can have up to 5 partners. Remove one before inviting someone new.",
    guardian_first: "A parent or guardian has to confirm first. To invite someone else instead, remove the first invite in Settings.",
    own_email: "That's your own email. Enter a parent or guardian's.",
    region: "Sunshine isn't open to teens in your country yet.",
    invite_throttled: "You can re-send an invite once a day. Please try again tomorrow.",
    email_failed: "We couldn't send the email just now. Please try again in a little while.",
    rate_limited: "That was a lot of tries. Please wait a minute and try again.",
    not_found: "That's already gone.",
    bad_url: `That doesn't look like a web address. Try something like https://sunshine.example.com. http:// works only for a private address (this ${DEVICE.word}, your network or Tailscale), like http://192.168.1.50:8092.`,
    cancelled: "Sign-in was cancelled.",
    failed: "Sign-in didn't complete. Please try again.",
    no_sign_in: "Sign-in didn't complete. Please try again.",
  };
  if (byCode[code]) return byCode[code];
  const s = e && e.status;
  if (s === 400) return "Something in that didn't look right. Please check it and try again.";
  if (s === 429 || s === 503) return "The server is busy. Please try again in a minute.";
  if (s >= 500) return "The server had a problem. Please try again in a little while.";
  return "Something went wrong. Please try again.";
}

function errorText(text) {
  return text ? h("div", { class: "error", role: "alert" }, icon("alert"), h("span", {}, text)) : null;
}

// iOS .alert / .confirmationDialog: a title, a message, and actions; resolves to the chosen action's value (or null).
function alertDialog({ title, text, actions }) {
  const d = h("dialog", {},
    h("div", { class: "msg" }, h("h2", {}, title), text ? h("p", { class: "secondary" }, text) : null),
    h("div", { class: `acts${actions.length === 2 ? " pair" : ""}` },
      actions.map((a) => h("button", { type: "button", class: a.role || "", onclick: () => d.close(a.value) }, a.label))));
  document.body.append(d);
  d.returnValue = "";
  d.showModal();
  return new Promise((resolve) => d.addEventListener("close", () => {
    const value = d.returnValue || null;
    d.remove();
    resolve(value);
  }, { once: true }));
}

const confirmDestructive = async (title, text, label) =>
  (await alertDialog({ title, text, actions: [{ label: "Cancel", role: "cancel", value: "" }, { label, role: "destructive", value: "ok" }] })) === "ok";

function segmented(label, options, value, onPick) {
  return h("div", { class: "segmented", role: "group", "aria-label": label },
    options.map(([v, text]) => h("button", { type: "button", "aria-pressed": String(v === value), onclick: () => onPick(v) }, text)));
}

function button(label, onclick, { prominent = true, compact = false, disabled = false, ariaLabel, iconName } = {}) {
  const cls = ["btn", prominent ? "" : "quiet", compact ? "compact" : ""].filter(Boolean).join(" ");
  return h("button", { type: "button", class: cls, onclick, disabled, "aria-label": ariaLabel }, iconName ? icon(iconName) : null, label);
}

function chip(text, color) {
  return h("span", { class: `chip ${color}` }, text);
}

// User text, a spacer, then the status chip (iOS ChipRow).
function chipRow(label, c) {
  return h("div", { class: "row" }, label, h("span", { class: "spacer" }), c);
}

function cardLabel(text, iconName) {
  return h("div", { class: "label headline" }, iconName ? icon(iconName) : null, text);
}

function card(title, iconName, ...children) {
  return h("section", { class: "card" }, title ? cardLabel(title, iconName) : null, ...children);
}

function footnote(text, extra) {
  return text ? h("p", { class: `footnote secondary${extra ? " " + extra : ""}` }, text) : null;
}

function toggle(label, checked, onChange) {
  return h("label", { class: "toggle" }, h("span", {}, label), h("span", { class: "spacer" }),
    h("input", { type: "checkbox", role: "switch", checked, onchange: (e) => onChange(e.target.checked) }));
}

// iOS Stepper with a DevValueRow label: the label and value, then − and +.
function stepper(label, valueText, { onMinus, onPlus, minusDisabled, plusDisabled }) {
  return h("div", { class: "stepper" },
    h("span", {}, label), h("span", { class: "spacer" }), h("span", { class: "value" }, valueText),
    h("span", { class: "steps" },
      h("button", { type: "button", "aria-label": `Less ${label}`, disabled: minusDisabled, onclick: onMinus }, "−"),
      h("button", { type: "button", "aria-label": `More ${label}`, disabled: plusDisabled, onclick: onPlus }, "+")));
}

function hourLabel(hour) {
  const d = new Date();
  d.setHours(hour, 0, 0, 0);
  return d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
}

// "just now", "5 minutes ago", "yesterday" (iOS .relative(presentation: .named)).
function relative(iso) {
  if (!iso) return null;
  const s = (Date.now() - Date.parse(iso)) / 1000;
  if (s < 60) return "just now";
  const rtf = new Intl.RelativeTimeFormat([], { numeric: "auto" });
  if (s < 3600) return rtf.format(-Math.round(s / 60), "minute");
  if (s < 86400) return rtf.format(-Math.round(s / 3600), "hour");
  return rtf.format(-Math.round(s / 86400), "day");
}

// "Nov 3, 2026, 12:00 PM" in this PC's time zone.
function dateTimeOf(iso) {
  const d = iso ? new Date(iso) : null;
  return d && !Number.isNaN(d.getTime()) ? d.toLocaleString([], { dateStyle: "medium", timeStyle: "short" }) : "";
}

function timeOf(iso) {
  return iso ? new Date(iso).toLocaleTimeString([], { hour: "numeric", minute: "2-digit", second: "2-digit" }) : null;
}

// The managed server shows as the website's address (Dec 14); the API stays on its own host. A self-hosted one shows
// its URL. As iOS's `ServerConfig.displayAddress`.
const shownAddress = (server) => (server.mode === "managed" ? "freesunshine.app" : server.baseUrl);

const two = (v) => (Math.round(v * 100) / 100).toFixed(2);

// MARK: - State

const ui = {
  status: null,
  // Signed out: "signin" | "server". Onboarding: "how" | "partners" | "change".
  route: null,
  // Signed in and onboarded: the page stack, Home first.
  stack: ["home"],
  motion: "fade",
  creating: false,
  partners: null,
  settings: null,
  devices: null,
  // Reports: the server's alerts of the last `reportsDays` days, newest first (GET /v1/reports).
  reports: null,
  reportsDays: 30,
  errors: {},
  busy: {},
};

const PRESETS = [
  ["low", "Low", { digest: 0.75, urgent: 0.95 }, "Report explicit content only"],
  ["medium", "Medium", { digest: 0.60, urgent: 0.90 }, "Also report swimwear or scant clothing"],
  ["high", "High", { digest: 0.45, urgent: 0.80 }, "Report anything suggestive"],
];
const presetFor = (t) => t && PRESETS.find(([, , p]) => Math.abs(p.digest - t.digest) < 0.001 && Math.abs(p.urgent - t.urgent) < 0.001);

const GUIDED = DEVICE.accessibility ? ["how", "partners", "monitor", "change"] : ["how", "partners", "change"];

// Home's verses (VerseText on iOS): a new one each time the window opens.
const VERSES = [
  ["And the peace of God, which passeth all understanding, shall keep your hearts and minds through Christ Jesus.", "Philippians 4:7"],
  ["Now the God of hope fill you with all joy and peace in believing, that ye may abound in hope, through the power of the Holy Ghost.", "Romans 15:13"],
  ["For God so loved the world, that he gave his only begotten Son, that whosoever believeth in him should not perish, but have everlasting life.", "John 3:16 (KJV)"],
];
const verseIndex = (() => {
  try {
    const next = (Number(localStorage.getItem("verseIndex")) + 1 || 0) % VERSES.length;
    localStorage.setItem("verseIndex", String(next));
    return next;
  } catch {
    return 0;
  }
})();

// The age question's answer: "child" | "teen" | "adult", kept on this device. The server hears "teen" or "adult" once
// signed in (`loadAccount`); a device set up before the question has none.
const age = {
  get: () => { try { return localStorage.getItem("ageGroup"); } catch { return ui.age || null; } },
  set: (v) => { ui.age = v; try { if (v) localStorage.setItem("ageGroup", v); else localStorage.removeItem("ageGroup"); } catch { /* kept in ui.age */ } },
};

let rendering = false;
function render() {
  if (rendering) return;
  rendering = true;
  try {
    draw();
  } finally {
    rendering = false;
  }
}

function draw() {
  // Keep focus and typed text across re-renders.
  const focused = document.activeElement && document.activeElement.id;
  const values = {};
  app.querySelectorAll("input[id]").forEach((i) => { values[i.id] = i.value; });
  const scroll = window.scrollY;
  const next = view();
  // Animate only when the page changes, not on every status redraw.
  const key = ui.status ? `${ui.status.signedIn}/${ui.status.onboardingComplete}/${ui.route}/${ui.stack.join(">")}` : "";
  const moved = key !== ui.shownKey;
  if (moved) next.classList.add(...["anim", ui.motion].filter(Boolean));
  ui.shownKey = key;
  app.replaceChildren(next);
  app.querySelectorAll("input[id]").forEach((i) => { if (values[i.id] !== undefined) i.value = values[i.id]; });
  if (focused) { const el = document.getElementById(focused); if (el) el.focus(); }
  window.scrollTo(0, moved ? 0 : scroll);
}

// Onboarding and signed-out routes: forward slides in from the right, back from the left (RouteMotion on iOS).
function go(route) {
  const order = ["signin", "server", ...GUIDED];
  ui.motion = order.indexOf(route) < order.indexOf(ui.route) ? "back" : "";
  ui.route = route;
  render();
}

function push(page) {
  ui.motion = "";
  ui.stack.push(page);
  if (page === "diagnostics" || page === "log" || page === "developer") refreshStatus(page !== "developer").then(render);
  if (page === "reports") loadReports().then(render);
  render();
}

// Reports from a click on the review notification, over whatever page was showing; back goes Home.
function openReports() {
  if (ui.stack[ui.stack.length - 1] !== "reports") {
    ui.motion = "";
    ui.stack = ["home", "reports"];
  }
  loadReports().then(render);
  render();
}

function pop() {
  ui.motion = "back";
  if (ui.stack.length > 1) ui.stack.pop();
  render();
}

async function refreshStatus(withLog) {
  // The Developer page's extras only while it's open: they cost the agent a little on every poll.
  const dev = ui.stack[ui.stack.length - 1] === "developer";
  const query = [withLog ? "log=1" : null, dev ? "dev=1" : null].filter(Boolean).join("&");
  try {
    ui.status = await api("GET", "/local/status" + (query ? `?${query}` : ""));
    ui.errors.agent = null;
  } catch (e) {
    ui.errors.agent = message(e);
  }
}

async function loadAccount() {
  await Promise.all([
    api("GET", "/v1/partners").then((r) => { ui.partners = r.items; ui.errors.partners = null; }, (e) => { ui.errors.partners = message(e); }),
    api("GET", "/v1/settings").then(sendAge).then((r) => { ui.settings = r; ui.errors.reports = null; }, (e) => { ui.errors.reports = message(e); }),
    api("GET", "/v1/devices").then((r) => { ui.devices = r.items; ui.errors.devices = null; }, (e) => { ui.errors.devices = message(e); }),
  ]);
}

// The settings, after telling the server the age group it doesn't have yet. It never makes a teen account an adult one.
async function sendAge(settings) {
  const mine = age.get();
  if (!mine || settings.age === mine || settings.age === "teen") return settings;
  try {
    return await api("PUT", "/v1/age", { group: mine });
  } catch (e) {
    if (e.status === 404) return settings; // a server from before the question
    throw e;
  }
}

async function loadReports() {
  ui.busy.reportsList = true;
  try {
    const r = await api("GET", "/v1/reports");
    ui.reports = Array.isArray(r && r.items) ? r.items : [];
    ui.reportsDays = (r && r.days) || 30;
    ui.errors.reportsList = null;
  } catch (e) {
    // A server from before reports has no such route.
    ui.errors.reportsList = e.status === 404 ? "This server doesn't have reports yet." : message(e);
  }
  ui.busy.reportsList = false;
}

function forgetAccount() {
  ui.partners = ui.settings = ui.devices = ui.reports = null;
  ui.stack = ["home"];
  age.set(null); // the next person to sign in is asked again
}

// MARK: - Views

function view() {
  const s = ui.status;
  // The agent is gone (quit or crashed): whatever was on screen is stale, so say so instead.
  if (!s || ui.errors.agent) {
    return h("div", { class: "screen" }, ui.errors.agent ? h("section", { class: "card" }, errorText(ui.errors.agent)) : footnote("Loading…"));
  }
  if (!s.signedIn) {
    const route = ui.route === "server" ? "server" : "signin";
    if (route === "signin" && !["teen", "adult"].includes(age.get())) return agePage();
    return { server: serverPage, signin: signInPage }[route]();
  }
  if (!s.onboardingComplete) {
    const route = GUIDED.includes(ui.route) ? ui.route : "how";
    return { how: howItWorks, partners: partnersPage, monitor: monitorPage, change: changePage }[route]();
  }
  const page = ui.stack[ui.stack.length - 1];
  const pages = { home, reports: reportsPage, settings: settingsPage, diagnostics: diagnosticsPage, log: logPage, developer: s.devBuild ? developerPage : home };
  return (pages[page] || home)();
}

const TITLES = { home: "Sunshine", reports: "Flagged events", settings: "Settings", diagnostics: "Diagnostics", log: "Console log", developer: "Developer" };

// A pushed page: the navigation bar (back with the previous page's title), then its cards.
function screen(title, trailing, ...cards) {
  const prev = ui.stack.length > 1 ? TITLES[ui.stack[ui.stack.length - 2]] : null;
  return h("div", {},
    h("header", { class: "navbar" },
      prev ? h("button", { type: "button", class: "navbtn lead", onclick: pop, "aria-label": `Back to ${prev}` }, icon("back"), prev) : null,
      h("h1", {}, title),
      trailing ? h("div", { class: "trail" }, trailing) : null),
    h("div", { class: "screen" }, ...cards));
}

// A card-sized row that opens another page (Home → Reports; Settings → Diagnostics, Developer; Diagnostics → Console log).
function pageLink(title, iconName, page) {
  return h("button", { type: "button", class: "card pagelink", onclick: () => push(page) },
    cardLabel(title, iconName), h("span", { class: "chev" }, icon("chevron")));
}

// MARK: - Signed out

function halo(iconName, big) {
  return h("div", { class: `halo${big ? " big" : ""}`, "aria-hidden": "true" }, h("span", {}, icon(iconName)));
}

// Before Sign in: the age group (AgeView on iOS). Someone under 13 stops here, and so does a teen where Sunshine isn't
// open to teens yet. Nothing is sent until they sign in.
function agePage() {
  const child = age.get() === "child";
  const title = child ? "Sunshine is for ages 13 and up" : ui.noTeens ? "Sunshine isn't open to teens in your country yet" : "How old are you?";
  const next = async () => {
    ui.errors.age = null;
    if (ui.ageChoice === "teen") {
      ui.busy.age = true; render();
      try {
        ui.noTeens = !(await api("GET", "/v1/age-rules")).teens;
        if (!ui.noTeens) age.set("teen");
      } catch (e) {
        ui.errors.age = message(e);
      }
      ui.busy.age = false;
    } else {
      age.set(ui.ageChoice);
    }
    render();
  };
  const options = [["child", "Under 13"], ["teen", "13 to 17"], ["adult", "18 or older"]];
  return h("div", { class: "solo" },
    h("div", { class: "body" },
      halo("sun", true),
      h("div", { class: "titled" }, h("h1", {}, title)),
      child || ui.noTeens ? null : h("div", { class: "ages", role: "radiogroup", "aria-label": title }, options.map(([v, label]) =>
        h("button", { type: "button", class: "card row", role: "radio", "aria-checked": String(ui.ageChoice === v), id: `age-${v}`, onclick: () => { ui.ageChoice = v; render(); } },
          h("span", {}, label), h("span", { class: "spacer" }), ui.ageChoice === v ? icon("check") : null))),
      errorText(ui.errors.age)),
    h("div", { class: "foot" },
      child ? null
        : ui.noTeens ? button("Back", () => { ui.noTeens = false; render(); }, { prominent: false })
          : button("Continue", next, { disabled: !ui.ageChoice || ui.busy.age })));
}

const TERMS = "By signing in you agree to the terms and privacy policy at freesunshine.app/terms and freesunshine.app/privacy.";

// The way back to the age question.
const changeAge = () => h("button", { type: "button", class: "plain changeage", onclick: () => { age.set(null); ui.ageChoice = null; render(); } }, "Change your age");

function signInPage() {
  const s = ui.status.signIn;
  const server = s.server || { mode: "managed", baseUrl: ui.status.managedUrl };
  const managed = server.mode === "managed";
  const host = server.mode === "managed" ? shownAddress(server) : (() => { try { return new URL(server.baseUrl).host; } catch { return server.baseUrl; } })();
  const err = errorText(ui.errors.signin || (s.error && message({ code: s.error })));
  const other = button("Use a different server", () => { ui.errors.signin = null; go("server"); }, { prominent: false, disabled: ui.busy.signin });
  if (s.auth !== "local") {
    // Sunshine, or a self-hosted server that signs in on the web (WorkOS).
    const start = async () => {
      ui.errors.signin = null;
      // Sign in goes to Sunshine unless "Use a different server" picked another one.
      if (!ui.status.signIn.server) {
        try { await api("POST", "/local/server", { mode: "managed" }); } catch (e) { ui.errors.signin = message(e); }
        await refreshStatus();
      }
      try { await api("POST", "/local/signin/browser"); } catch (e) { ui.errors.signin = message(e); }
      await refreshStatus(); render();
    };
    return h("div", { class: "solo" },
      h("div", { class: "body" },
        halo("sun", true),
        h("div", { class: "titled" },
          h("h1", {}, managed ? "Sign in to Sunshine" : "Sign in"),
          h("p", { class: "secondary" }, s.awaitingBrowser ? "Finish signing in in your browser." : "You'll sign in on a secure web page, then come right back here.")),
        h("div", { class: "serverchip" }, icon("lock"), h("div", { class: "stack s0" }, h("span", { class: "strong footnote" }, "Sunshine"), h("span", { class: "footnote secondary" }, host))),
        err),
      h("div", { class: "foot" }, footnote(TERMS, "center"), changeAge(), button(s.awaitingBrowser ? "Open the page again" : "Continue", start), other));
  }
  const creating = ui.creating;
  const submit = async (ev) => {
    ev.preventDefault();
    const f = document.getElementById("signin-form");
    const username = f.username.value.trim().toLowerCase();
    const password = f.password.value;
    if (!/^[a-z0-9._-]{3,32}$/.test(username)) { ui.errors.signin = "Usernames are 3 to 32 lowercase letters, numbers, dots, dashes or underscores."; render(); return; }
    if (creating && password.length < 10) { ui.errors.signin = "Passwords need at least 10 characters."; render(); return; }
    ui.busy.signin = true; ui.errors.signin = null; render();
    try {
      const body = { username, password };
      if (creating) { body.name = f.name.value.trim(); body.email = f.email.value.trim(); }
      await api("POST", creating ? "/local/register" : "/local/signin/password", body);
      ui.route = "how";
    } catch (e) {
      ui.errors.signin = message(e, true);
    }
    ui.busy.signin = false;
    await refreshStatus(); render();
  };
  const title = creating ? "Create your account" : "Sign in";
  return h("div", { class: "solo" },
    h("div", { class: "body" },
      halo("sun", true),
      h("div", { class: "titled" }, h("h1", {}, title)),
      h("div", { class: "serverchip" }, icon("lock"), h("div", { class: "stack" }, h("span", { class: "strong footnote" }, "Your own server"), h("span", { class: "footnote secondary" }, host))),
      h("form", { id: "signin-form", onsubmit: submit },
        creating ? h("input", { id: "name", name: "name", required: true, maxlength: "60", autocomplete: "name", placeholder: "Your name", "aria-label": "Your name" }) : null,
        h("input", { id: "username", name: "username", required: true, autocomplete: "username", spellcheck: "false", placeholder: "Username", "aria-label": "Username" }),
        h("input", { id: "password", name: "password", type: "password", required: true, autocomplete: creating ? "new-password" : "current-password", placeholder: "Password", "aria-label": "Password" }),
        creating ? h("input", { id: "email", name: "email", type: "email", autocomplete: "email", placeholder: "Email (optional)", "aria-label": "Email (optional)" }) : null,
        creating ? footnote("Usernames are 3 to 32 lowercase letters, numbers, dots, dashes or underscores. Passwords need at least 10 characters.") : null,
        h("button", { type: "submit", hidden: true })),
      h("button", { type: "button", class: "plain", onclick: () => { ui.creating = !creating; ui.errors.signin = null; render(); } },
        creating ? "Have an account? Sign in" : "New here? Create an account"),
      err),
    h("div", { class: "foot" },
      footnote(TERMS, "center"), changeAge(),
      button(ui.busy.signin ? "…" : creating ? "Create account" : "Sign in", submit, { disabled: ui.busy.signin }),
      other));
}

// "Use a different server": the address of a self-hosted Sunshine server (ServerConnectView on iOS).
function serverPage() {
  const connect = async () => {
    const url = (document.getElementById("server-url") || {}).value || "";
    ui.busy.server = true; ui.errors.server = null; render();
    try {
      await api("POST", "/local/server", { mode: "selfHosted", url });
      await refreshStatus();
      ui.creating = false;
      ui.busy.server = false;
      go("signin");
      return;
    } catch (e) {
      ui.errors.server = message(e);
    }
    ui.busy.server = false; render();
  };
  const back = async () => {
    // Back is Sign in with Sunshine.
    try { await api("POST", "/local/server", { mode: "managed" }); } catch { /* the sign-in page shows the error */ }
    await refreshStatus();
    ui.errors.server = null;
    go("signin");
  };
  return h("div", { class: "solo" },
    h("div", { class: "body" },
      halo("server", true),
      h("div", { class: "titled" },
        h("h1", {}, "Self-hosted server"),
        h("p", { class: "secondary" }, "Enter the IP address or domain name for a Sunshine server")),
      h("form", { onsubmit: (e) => { e.preventDefault(); connect(); } },
        h("input", { id: "server-url", type: "url", placeholder: "sunshine.example.com or 192.168.1.50", "aria-label": "Server address", spellcheck: "false" }),
        errorText(ui.errors.server))),
    h("div", { class: "foot" },
      button(ui.busy.server ? "Connecting…" : "Connect", connect, { disabled: ui.busy.server }),
      button("Back", back, { prominent: false })));
}

// MARK: - Onboarding

// One guided page (OnboardingPage on iOS): back and the progress segments, the title (under a halo when given), the
// content, and the footer's buttons.
function onboardingPage(route, title, iconName, content, footer) {
  const step = GUIDED.indexOf(route);
  const back = () => {
    if (step > 0) go(GUIDED[step - 1]);
  };
  return h("div", { class: "onb" },
    h("div", { class: "top" },
      h("button", { type: "button", class: "navbtn", onclick: back, disabled: step === 0, "aria-label": "Back" }, icon("back")),
      h("div", { class: "progress", "aria-label": `Step ${step + 1} of ${GUIDED.length}` },
        GUIDED.map((_, i) => h("span", { class: i <= step ? "on" : "" })))),
    h("div", { class: "body" },
      iconName ? h("div", { class: "titled" }, halo(iconName), h("h1", {}, title)) : h("h1", {}, title),
      content),
    h("div", { class: "foot" }, footer));
}

// The user's "How it works" copy in the iOS steps; Windows checks the whole screen whenever Sunshine runs.
function howItWorks() {
  const steps = [
    ["eye", "What we check", [["Your screen while Sunshine is running", chip("Always", "sage")]]],
    ["lock", `Checked on your ${DEVICE.word}`, [["Everything is processed on your device"]]],
    ["send", "What gets sent", [["If something is caught: only the time, the kind of content, and the website or app name (when known) go to our server"]]],
    ["mail", "Your partners hear about it", [["Your accountability partners are emailed right away for anything serious, and get a regular summary"]]],
  ];
  const rail = h("div", { class: "steps-rail" }, steps.map(([ic, title, lines], i) =>
    h("div", { class: "step" },
      h("div", { class: "gutter" }, h("span", { class: "dot" }, icon(ic)), i < steps.length - 1 ? h("span", { class: "rail" }) : null),
      h("div", { class: "text" },
        h("div", { class: "headline" }, title),
        lines.map(([text, c]) => {
          const line = h("div", { class: "line" }, h("span", {}, text));
          return c ? chipRow(line, c) : line;
        })))));
  return onboardingPage("how", "How it works", null, rail,
    button("Continue", () => { go("partners"); loadAccount().then(render); }));
}

function partnersPage() {
  // Not without the settings: loading them is what tells the server the age group.
  const ready = ui.settings && (ui.partners || []).some((p) => p.status !== "stopped");
  return onboardingPage("partners", "Accountability partners", "people",
    [h("p", { class: "secondary center" }, "We'll email them an invite. Reports start once they confirm."), h("section", { class: "card" }, partnersEditor(false))],
    button("Continue", () => go(GUIDED[GUIDED.indexOf("partners") + 1]), { disabled: !ready }));
}

// Android: one of the phone's own settings screens (`accessibility`, or `app-info` for restricted settings).
function openSetting(which) {
  if (window.SunshineNative && window.SunshineNative.open) window.SunshineNative.open(which);
}

// Android: the accessibility service, with what it sees and sends said before the user turns it on (Google Play's
// prominent disclosure), and how to turn it on.
function monitorPage() {
  const on = ui.status.accessibility;
  const lines = [
    "Sunshine uses Android's accessibility service to see your screen. It takes a screenshot every few seconds and reads the text on screen and the web address in your browser.",
    "Everything is checked on this phone. Screenshots and text are never stored or sent.",
    "If something is caught, only the time, the kind of content, and the website or app name go to our server, and your accountability partners are told.",
    "Sunshine doesn't tap, type or change anything on your phone.",
  ];
  const steps = [
    "Tap Agree, then choose Sunshine (under Downloaded apps) and turn it on.",
    "If Android says the setting is restricted, open App info, tap ⋮, choose Allow restricted settings, and try again.",
  ];
  return onboardingPage("monitor", "Turn on monitoring", "eye",
    [h("section", { class: "card" }, lines.map((t) => h("p", {}, t))),
      on ? h("section", { class: "card" }, chipRow(cardLabel("Screen monitoring", "monitor"), chip("On", "sage")))
        : h("section", { class: "card" }, steps.map((t) => h("p", { class: "secondary" }, t)),
          button("Open App info", () => openSetting("app-info"), { prominent: false, compact: true }))],
    on ? button("Continue", () => go("change"))
      : [button("Agree", () => openSetting("accessibility")), button("Not now", () => go("change"), { prominent: false })]);
}

function changePage() {
  const begin = async () => {
    try { await api("POST", "/local/onboarding-complete"); } catch (e) { ui.errors.change = message(e); }
    ui.stack = ["home"]; ui.motion = "fade";
    await refreshStatus(); render();
  };
  return onboardingPage("change", "It's time for a change", "sun",
    [h("section", { class: "card loose" },
      h("p", { class: "headline" }, "Sunshine is not designed to replace real accountability."),
      h("p", {}, "Victory will come from building your relationships and being open and honest with your accountability partners. Talk to them often! Spend time in the Bible every day. Share what you're learning. And live the life God meant for you to live: free from sin through His power.")),
    errorText(ui.errors.change)],
    button("Begin", begin));
}

// MARK: - Home

function home() {
  return screen("Sunshine",
    h("button", { type: "button", class: "navbtn", onclick: () => push("settings"), "aria-label": "Settings" }, icon("gear")),
    homeStatusCard(),
    homePartnersCard(),
    pageLink("Flagged events", "mail", "reports"),
    syncStatus(),
    h("div", { class: "verse" }, h("span", { class: "text" }, VERSES[verseIndex][0]), h("span", { class: "ref" }, `~ ${VERSES[verseIndex][1]}`)));
}

// Home on Windows (the owner, Dec 18): Screen monitoring's own card, then a Sunshine Shield card with the Shield mark and
// its switch, so the switch doesn't read as turning Sunshine off. Where the agent doesn't report `shield` (Android),
// the monitoring card alone.
function homeStatusCard() {
  const s = ui.status;
  if (typeof s.shield !== "boolean") return monitoringCard();
  return [monitoringCard(),
    h("section", { class: "card" },
      h("div", { class: "row hero" },
        h("img", { src: "shield.svg", alt: "", class: `hero-mark${s.shield ? "" : " off"}` }),
        h("div", { class: "stack s4 grow" },
          toggle("Sunshine Shield", s.shield, setShield),
          footnote("Automatically block the screen when content is detected."))),
      errorText(ui.errors.shield))];
}

// Monitoring's chip, and a line when it isn't running.
function monitoringState() {
  const s = ui.status;
  let c = chip("Active", "sage"), detail = null;
  if (s.paused) { c = chip("Paused", "coral"); detail = `Paused while ${s.paused}.`; }
  else if (s.stats.lastScanAt && !s.capturing) { c = chip("Not Active", "coral"); detail = "Sunshine can't see the screen. It tries again every few seconds."; }
  else if (!s.stats.lastScanAt) { c = chip("Starting…", "accent"); }
  return { c, detail };
}

// Screen monitoring (ScreenShareCard on iOS). It runs whenever Sunshine does; Quit is in the tray.
function monitoringCard() {
  const s = ui.status;
  if (DEVICE.accessibility && s.signedIn && !s.accessibility) {
    return h("section", { class: "card" },
      chipRow(cardLabel("Screen monitoring", "monitor"), chip("Off", "coral")),
      footnote("Turn on Sunshine in Accessibility settings to start monitoring."),
      button("Turn on", () => openSetting("accessibility"), { compact: true }));
  }
  const { c, detail } = monitoringState();
  return h("section", { class: "card" },
    chipRow(cardLabel("Screen monitoring", "monitor"), c),
    footnote(detail));
}

function partnerRow(p, trailing) {
  const badge = p.status === "active" ? chip("Active", "sage") : p.status === "stopped" ? chip("Stopped", "coral") : chip("Pending", "accent");
  return h("div", { class: "listrow" }, h("span", { class: "main" }, p.email), badge, trailing || null);
}

function homePartnersCard() {
  const list = ui.partners;
  return card("Partners", "people",
    list === null ? (ui.errors.partners ? errorText(ui.errors.partners) : footnote("Loading…")) :
      list.length ? list.map((p) => partnerRow(p)) : h("p", { class: "secondary" }, "No partners yet. Invite someone in Settings."));
}

// Last synced, and while a test runs its chip; between the cards and the verse.
function syncStatus() {
  const s = ui.status;
  const when = relative(s.sync.lastAt);
  const retrying = s.sync.lastResult && s.sync.lastResult.startsWith("failed") ? " · retrying soon" : "";
  const until = s.testMode && s.testUntil ? Date.parse(s.testUntil) : 0;
  const minutes = Math.ceil((until - Date.now()) / 60000);
  return h("div", { class: "syncline" },
    h("span", {}, when ? `Last synced ${when}${retrying}` : `Not synced yet${retrying}`),
    minutes > 0 && s.devBuild
      ? h("button", { type: "button", class: "chiplink", onclick: () => push("developer"), "aria-label": "Test mode on, opens Developer" }, chip(`Test mode on: ${minutes}m left`, "accent"))
      : minutes > 0 ? chip(`Test mode on: ${minutes}m left`, "accent") : null);
}

// MARK: - Reports

// What partners were sent, worded by the server as the emails word them: shown verbatim, only `what` capitalised.
// Only what the next report will carry: an alert a report already sent isn't shown (an urgent one emailed at once is,
// until its report). The intro is the user's own copy (CLAUDE.md).
function reportsPage() {
  const list = ui.reports === null ? null : ui.reports.filter((r) => r.status !== "reported");
  const refresh = async () => {
    ui.busy.reportsList = true; render();
    await loadReports(); render();
  };
  return screen("Flagged events",
    h("button", { type: "button", class: "navbtn", onclick: refresh, disabled: ui.busy.reportsList, "aria-label": "Refresh" }, icon("sync")),
    h("p", { class: "secondary" }, "These were captured by Sunshine and will be in your next report to your accountability partners. If you think one was flagged incorrectly, press “False alarm” and your partners will see that. As always, we recommend talking to your partners first about anything even potentially concerning, so they can help you find victory."),
    h("section", { class: "card" },
      list === null ? (ui.errors.reportsList ? null : footnote("Loading…")) :
        list.length ? list.map((r, i) => [i ? h("div", { class: "divider" }) : null, reportRow(r)]) :
          h("p", { class: "secondary" }, "Nothing is waiting for your next report."),
      errorText(ui.errors.reportsList)));
}

function reportStatus(r) {
  if (r.status === "emailed") return "Sent to your partners";
  if (r.status === "next_report") return "In your next report";
  if (r.status === "reported") return r.reported_at ? `Sent in your report · ${dateTimeOf(r.reported_at)}` : "Sent in your report";
  return null;
}

// Time, where, what, the evidence and confidence when there are any, what happened to it, and the emails' badges.
function reportRow(r) {
  const what = r.what ? r.what.charAt(0).toUpperCase() + r.what.slice(1) : "";
  const strength = [r.evidence, r.confidence].filter(Boolean).join(" · ");
  const status = reportStatus(r);
  return h("div", { class: "report stack s4" },
    h("div", { class: "row s8" },
      h("span", { class: "strong" }, dateTimeOf(r.at)), h("span", { class: "spacer" }),
      r.test ? chip("Test", "muted") : null,
      r.tier === "urgent" ? chip("Urgent", "coral") : chip("Concerning", "accent")),
    r.where ? h("span", {}, r.where) : null,
    what ? h("span", {}, what) : null,
    footnote(strength),
    r.note ? footnote(r.note) : null,
    status ? h("p", { class: "footnote" }, status) : null,
    falseAlarmRow(r));
}

// The false-alarm mark and its button (a server before Nov 5 sends no mark). Partners see a mark once a report shows
// it; from then on it stays (the server answers 409).
function falseAlarmRow(r) {
  if (r.test || typeof r.false_alarm !== "boolean") return null;
  const saving = ui.busy[`falseAlarm:${r.id}`];
  const set = async (on) => {
    ui.busy[`falseAlarm:${r.id}`] = true; ui.errors.reportsList = null; render();
    try {
      await api("POST", `/v1/reports/${encodeURIComponent(r.id)}/false-alarm`, { false_alarm: on });
      r.false_alarm = on;
    } catch (e) {
      if (e.status === 409) await loadReports();
      else ui.errors.reportsList = "Couldn't save that. Check your connection and try again.";
    }
    ui.busy[`falseAlarm:${r.id}`] = false; render();
  };
  return [
    h("div", { class: "row s8" },
      r.false_alarm ? chip("False alarm", "sage") : null, h("span", { class: "spacer" }),
      r.false_alarm_locked ? null :
        button(saving ? "Saving…" : r.false_alarm ? "Undo false alarm" : "False alarm", () => set(!r.false_alarm),
          { prominent: false, compact: true, disabled: !!saving })),
    r.false_alarm ? footnote(r.false_alarm_locked ? "Your partners saw this in a report." : "Your partners will see this in your next report.") : null,
  ];
}

// MARK: - Settings

// Its own place in Settings for the Reports page, where alerts can be marked as false alarms (Home's link opens the same).
function flaggedEventsCard() {
  return card("Flagged events", "mail",
    footnote("See what will be in your next report, and mark a false alarm so your partners know."),
    h("div", { class: "btnrow" }, button("Open flagged events", () => push("reports"), { compact: true })));
}

function settingsPage() {
  return screen("Settings", null,
    card("Partners", null, partnersEditor(true)),
    reportsCard(),
    flaggedEventsCard(),
    sensitivityCard(),
    monitoringCard(),
    devicesCard(),
    shieldCard(),
    updatesCard(),
    accountCard(),
    pageLink("Diagnostics", "pulse", "diagnostics"),
    ui.status.devBuild ? pageLink("Developer", "wrench", "developer") : null);
}

// Partner list, invite field and (in Settings) remove with confirmation (PartnersEditor on iOS).
function partnersEditor(allowsRemove) {
  const list = ui.partners;
  const invite = async (ev) => {
    if (ev) ev.preventDefault();
    const field = document.getElementById("partner-email");
    const address = (field ? field.value : "").trim().toLowerCase();
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(address)) { ui.errors.partners = "That email doesn't look quite right. Please check it."; render(); return; }
    ui.busy.partner = true; ui.errors.partners = null; render();
    try {
      const p = await api("POST", "/v1/partners", { email: address });
      ui.partners = [...(ui.partners || []).filter((x) => x.id !== p.id), p].sort((a, b) => a.email.localeCompare(b.email));
      const f = document.getElementById("partner-email");
      if (f) f.value = "";
    } catch (e) {
      ui.errors.partners = message(e);
      // The server keeps the pending row even when the email fails.
      try { ui.partners = (await api("GET", "/v1/partners")).items; } catch { /* keep what we had */ }
    }
    ui.busy.partner = false; render();
  };
  const remove = async (p) => {
    const ok = await confirmDestructive(`Remove ${p.email}?`,
      p.status === "active" ? "We'll email them to let them know they won't get your reports anymore." : "Their invite will be canceled.", "Remove");
    if (!ok) return;
    ui.errors.partners = null;
    try {
      await api("DELETE", `/v1/partners/${encodeURIComponent(p.id)}`);
    } catch (e) {
      if (e.status === 502) ui.errors.partners = "We couldn't email them, so they're still on your list. Please try again later.";
      else if (e.status !== 404) ui.errors.partners = message(e);
    }
    try { ui.partners = (await api("GET", "/v1/partners")).items; } catch { /* keep what we had */ }
    render();
  };
  // A teen's reports are held (`guardian` in the settings, as on iOS).
  const held = {
    needed: "Invite a parent or guardian first. Nothing is reported until they confirm.",
    region: "Sunshine isn't open to teens in your country yet, so nothing is reported.",
  }[ui.settings && ui.settings.guardian];
  return h("div", { class: "stack s12" },
    footnote(held),
    h("form", { class: "row s8", onsubmit: invite },
      h("input", { id: "partner-email", name: "email", type: "email", placeholder: "name@example.com", "aria-label": "Partner's email", autocomplete: "email" }),
      h("button", { type: "submit", class: "btn compact", disabled: ui.busy.partner }, "Invite")),
    errorText(ui.errors.partners),
    list && list.length ? h("div", { class: "divider" }) : null,
    list === null ? footnote("Loading…") : list.map((p) => partnerRow(p,
      allowsRemove ? h("button", { type: "button", class: "plain icononly", "aria-label": `Remove ${p.email}`, disabled: ui.busy.partner, onclick: () => remove(p) }, icon("trash")) : null)));
}

// Sends one change; on failure shows why and reloads the server's values (as on iOS).
async function saveSettings(update, key) {
  ui.errors[key] = null;
  try {
    ui.settings = await api("PUT", "/v1/settings", update);
  } catch (e) {
    ui.errors[key] = message(e);
    try { ui.settings = await api("GET", "/v1/settings"); } catch { /* keep what we had */ }
  }
  render();
}

function reportsCard() {
  const st = ui.settings;
  return card("Reports", null,
    st ? [
      segmented("How often", [["daily", "Daily"], ["weekly", "Weekly"]], st.digest_freq, (v) => { st.digest_freq = v; render(); saveSettings({ digest_freq: v }, "reports"); }),
      h("div", { class: "row" },
        h("span", {}, "Send at"), h("span", { class: "spacer" }),
        h("select", { "aria-label": "Send at", onchange: (e) => { const v = Number(e.target.value); st.digest_hour = v; saveSettings({ digest_hour: v }, "reports"); } },
          Array.from({ length: 24 }, (_, hr) => h("option", { value: String(hr), selected: hr === st.digest_hour }, hourLabel(hr))))),
      footnote(st.digest_freq === "weekly" ? "Your partners get one summary a week." : "Your partners get one summary a day."),
    ] : ui.errors.reports ? null : footnote("Loading…"),
    errorText(ui.errors.reports));
}

function sensitivityCard() {
  const st = ui.settings;
  const preset = st && presetFor(st.thresholds);
  const info = () => alertDialog({
    title: "Reporting sensitivity",
    text: "Reporting sensitivity options are here for you to adjust how aggressive the monitoring is. We start everyone on High so that you get used to fleeing sin before it turns into relapse. You'll find yourself start to dodge even the most mild content, and that is exactly what victory looks like. If you find that there are too many false positives, try lowering to Medium.",
    actions: [{ label: "OK", role: "cancel", value: "ok" }],
  });
  const apply = (p) => {
    st.thresholds = p[2]; render();
    saveSettings({ thresholds: p[2] }, "sensitivity");
  };
  const pick = async (k) => {
    const p = PRESETS.find(([key]) => key === k);
    // Lower sensitivity means a higher alert threshold: that waits for the alert.
    if (p[2].digest > st.thresholds.digest + 0.001) {
      const ok = await alertDialog({
        title: "Lower sensitivity?",
        text: "Lowering the reporting sensitivity will alert your accountability partners. We recommend you talk to them first, before making this change.",
        actions: [{ label: `Lower to ${p[1]}`, role: "destructive", value: "ok" }, { label: "Cancel", role: "cancel", value: "" }],
      });
      if (ok !== "ok") return;
    }
    apply(p);
  };
  const dev = ui.status.developer && ui.status.developer.thresholds;
  return h("section", { class: "card" },
    h("div", { class: "row" },
      h("span", { class: "headline" }, "Sensitivity"), h("span", { class: "spacer" }),
      h("button", { type: "button", class: "plain caption strong", onclick: info }, icon("info"), "What is this?")),
    st ? [
      segmented("Sensitivity", PRESETS.map(([k, t]) => [k, t]), preset && preset[0], pick),
      h("div", { class: "levels" },
        PRESETS.map(([k, t, , detail]) => h("div", { class: `lvl${preset && preset[0] === k ? " on" : ""}` }, h("b", {}, t), h("span", {}, detail))),
        preset ? null : footnote("Custom. Set on the server.")),
      footnote("Only lower the sensitivity if you've had a conversation with your accountability partners first."),
    ] : ui.errors.sensitivity ? null : footnote("Sensitivity loads from your server."),
    dev ? h("p", { class: "warnline" }, `Overridden in Developer: concerning from ${two(dev.digest)}, urgent from ${two(dev.urgent)}.`) : null,
    errorText(ui.errors.sensitivity));
}

// Automatic updates (the Mac's Updates card). Only the Windows agent reports `autoUpdate`; Android updates through
// its store, so the card hides there.
function updatesCard() {
  const s = ui.status;
  if (typeof s.autoUpdate !== "boolean") return null;
  const set = async (on) => {
    ui.errors.updates = null;
    try { await api("PUT", "/local/auto-update", { on }); } catch (e) { ui.errors.updates = message(e); }
    await refreshStatus(); render();
  };
  return card("Updates", null,
    toggle("Automatic updates", s.autoUpdate, set),
    footnote("Sunshine checks for a new version every 6 hours and installs it on its own."),
    errorText(ui.errors.updates));
}

async function setShield(on) {
  ui.errors.shield = null;
  try { await api("PUT", "/local/shield", { on }); } catch (e) { ui.errors.shield = message(e); }
  await refreshStatus(); render();
}

// Sunshine Shield (Dec 17, Windows first). Only the Windows agent reports `shield`, so the card hides elsewhere.
function shieldCard() {
  const s = ui.status;
  if (typeof s.shield !== "boolean") return null;
  return card("Sunshine Shield", null,
    toggle("Sunshine Shield", s.shield, setShield),
    footnote("When Sunshine sees explicit content, it covers every screen and mutes the sound until the content has passed. From the cover you can close an app or mark a false alarm. Your partners see the alert as concerning, with a note that Sunshine Shield blocked it."),
    errorText(ui.errors.shield));
}

function devicesCard() {
  const list = ui.devices;
  const remove = async (d) => {
    const ok = await confirmDestructive(`Remove ${d.name}?`, "That device will be signed out. If it's this one, you'll need to sign in again.", "Remove");
    if (!ok) return;
    ui.errors.devices = null;
    try {
      await api("DELETE", `/v1/devices/${encodeURIComponent(d.id)}`);
    } catch (e) {
      if (e.status !== 404) ui.errors.devices = message(e);
    }
    try { ui.devices = (await api("GET", "/v1/devices")).items; } catch { /* keep what we had */ }
    await refreshStatus(); render();
  };
  return card("Devices", null,
    list === null ? (ui.errors.devices ? null : h("p", { class: "secondary" }, "Loading your devices…")) :
      list.map((d) => h("div", { class: "listrow" },
        h("div", { class: "main stack s0" },
          h("span", {}, d.name),
          h("span", { class: "footnote secondary" }, d.last_sync_at ? `Last synced ${relative(d.last_sync_at)}` : "Hasn't synced yet")),
        h("button", { type: "button", class: "plain icononly", "aria-label": `Remove ${d.name}`, onclick: () => remove(d) }, icon("trash")))),
    errorText(ui.errors.devices));
}

function accountCard() {
  const signOut = async () => {
    const ok = await confirmDestructive("Sign out?", `Monitoring turns off on this ${DEVICE.word}, and your partners will see it stop. You can sign back in anytime.`, "Sign out");
    if (!ok) return;
    ui.busy.account = true; render();
    try { await api("POST", "/local/signout"); } catch (e) { ui.errors.account = message(e); }
    ui.busy.account = false;
    forgetAccount(); ui.route = "signin";
    await refreshStatus(); render();
  };
  const del = async () => {
    const ok = await confirmDestructive("Delete your account?", "Your partners will be emailed that your account was deleted. Your reports and settings are erased, and this can't be undone.", "Delete account");
    if (!ok) return;
    ui.busy.account = true; render();
    try {
      await api("POST", "/local/delete-account");
      forgetAccount(); ui.route = "signin";
    } catch (e) {
      ui.errors.account = message(e);
    }
    ui.busy.account = false;
    await refreshStatus(); render();
  };
  const server = ui.status.server;
  return card("Account", null,
    server ? h("div", { class: "stack s0" },
      h("span", {}, server.mode === "managed" ? "Sunshine" : "Your own server"),
      h("span", { class: "footnote secondary" }, shownAddress(server))) : null,
    button("Sign out", signOut, { prominent: false, disabled: ui.busy.account }),
    button("Delete account", del, { prominent: false, disabled: ui.busy.account, iconName: "trash" }),
    errorText(ui.errors.account));
}

// MARK: - Diagnostics

function diagnosticsPage() {
  const s = ui.status;
  const row = (k, v) => h("div", { class: "kv stack s0" }, h("span", { class: "k" }, k), h("span", { class: "v" }, v));
  const state = s.paused ? `paused (${s.paused})` : s.stats.lastScanAt && !s.capturing ? "can't see the screen" : "active";
  return screen("Diagnostics", null,
    h("section", { class: "card" },
      row("Monitoring state", state),
      row("Monitors", `${s.stats.healthy} of ${s.stats.outputs} captured`),
      row("Last check", timeOf(s.stats.lastScanAt) || "None yet"),
      row("Last change on screen", timeOf(s.stats.lastChangeAt) || "None yet"),
      row("Last sync", s.sync.lastAt ? new Date(s.sync.lastAt).toLocaleString() : "Not since Sunshine started"),
      row("Last sync result", s.sync.lastResult || "None yet"),
      row("Waiting to send", `${s.queue} events`),
      row("Detection", s.stats.model || "Loads when a photo is on screen."),
      row("Photos checked", `${s.stats.regionsScored || 0} (${s.stats.stage2Runs || 0} looked at closer)`),
      row("Frames checked", `${s.stats.framesAnalyzed} (${s.stats.ocrRuns} read for text)`),
      row("Text (OCR)", s.stats.ocr || "—"),
      row("Memory", `${s.memory.workingSetMb} MB in use (${s.memory.privateMb} MB private)`),
      row("Server", s.server ? `${s.server.mode === "managed" ? "Sunshine (managed)" : "Self-hosted"} · ${shownAddress(s.server)}` : "Not chosen"),
      row(`This ${DEVICE.word}`, `${s.device} · ${s.os}`),
      row("App version", s.version)),
    pageLink("Console log", "doc", "log"));
}

function logPage() {
  const s = ui.status;
  return screen("Console log", null,
    h("section", { class: "card" },
      s.log ? h("pre", { class: "log" }, s.log.join("\n")) : footnote("Loading…"),
      DEVICE.logFolder ? button("Open log folder", () => api("POST", "/local/open-logs"), { prominent: false, compact: true }) : null));
}

// MARK: - Developer

// Settings → Developer (pre-release builds), as on iOS: what the detector is doing now, the server's tuning, test
// mode, the detection settings, the models and a few tools. Tuning is local only: nothing here reaches the server or
// partners, except test mode and Send report now.
function developerPage() {
  return screen("Developer", null, nowCard(), tuningCard(), testModeCard(), pipelineCard(), cutOffsCard(), modelsCard(), toolsCard());
}

function devCard(title, iconName, ...children) {
  return h("section", { class: "card loose" }, cardLabel(title, iconName), ...children);
}

// A control with a line under it saying what it does (DevSetting).
function devSetting(note, ...control) {
  return h("div", { class: "stack" }, ...control, footnote(note));
}

function valueRow(label, value) {
  return h("div", { class: "row" }, h("span", {}, label), h("span", { class: "spacer" }), h("span", { class: "secondary mono" }, value));
}

function readout(title, text) {
  return h("div", { class: "readout stack s4" }, h("span", { class: "t" }, title), h("span", { class: "v" }, text));
}

async function setDeveloper(changes) {
  ui.errors.dev = null;
  try {
    ui.status.developer = await api("PUT", "/local/developer", changes);
  } catch (e) {
    ui.errors.dev = message(e);
  }
  await refreshStatus(); render();
}

function nowCard() {
  const s = ui.status;
  const m = s.minute;
  const each = (n, ms) => (n ? `${n} × ${Math.round(ms / n)} ms` : "none");
  const minute = m ? [
    devSetting(`Sunshine's CPU over the last minute of scanning, as a share of one core (${two(m.cpuPctAll)}% of the whole PC). Power: ${m.power}.`,
      valueRow("CPU", `${m.cpuPct.toFixed(1)}%`)),
    h("div", { class: "stack s8" },
      valueRow("Scans", `${m.ticks} (${m.changedTicks} with a change)`),
      valueRow("Frames read", m.frames ? `${m.frames} × ${(m.frameMs / m.frames).toFixed(1)} ms` : "none"),
      valueRow("Photos (Marqo)", `${each(m.marqo.runs, m.marqo.ms)}${m.marqo.loads ? `, loaded ${m.marqo.loads}×` : ""}`),
      valueRow(`Closer looks (${m.stage2.model.replace(/^s2=/, "")})`, `${each(m.stage2.runs, m.stage2.ms)}${m.stage2.loads ? `, loaded ${m.stage2.loads}× (${Math.round(m.stage2.loadMs / m.stage2.loads)} ms)` : ""}`),
      valueRow("Sent by", `Marqo ${m.stage2.cues.marqo} · skin ${m.stage2.cues.skin} · window ${m.stage2.cues.window} · every ${m.stage2.cues.always} · add-on ${m.stage2.cues.vision || 0}`),
      valueRow("Skipped (Marqo alone)", String(m.stage2.skipped)),
      valueRow("Add-on overruled (stood in)", `${m.stage2.overruled || 0} (${m.stage2.standIns || 0})`),
      valueRow("Text read (OCR)", each(m.ocr.runs, m.ocr.ms)),
      valueRow("Window checks", String(m.windowPasses)),
      valueRow("Seen before (no model run)", String(m.seenHits))),
    readout("Last minute's log line", m.line),
  ] : footnote("The first minute's numbers come after a minute of scanning (the log gets a stats line each minute).");
  return devCard("Now", "pulse",
    devSetting("This process's memory in use, the number Task Manager shows.", valueRow("Memory", `${Math.round(s.memory.workingSetMb)} MB`)),
    minute,
    readout("Last scored", s.stats.lastScored || "Nothing scored yet."));
}

function tuningCard() {
  const t = ui.status.tuning || {};
  const syncNow = async () => {
    ui.busy.tuning = t.checkedAt || "never";
    render();
    try { await api("POST", "/local/tuning/sync"); } catch (e) { ui.errors.tuning = message(e); ui.busy.tuning = null; }
    render();
  };
  // Asking runs in the agent; the status poll shows when it's done.
  if (ui.busy.tuning && (t.checkedAt || "never") !== ui.busy.tuning) ui.busy.tuning = null;
  return devCard("Server tuning", "sync",
    h("div", { class: "stack s8" },
      valueRow("Version", t.version || (t.json ? "unnamed" : "none")),
      valueRow("Last asked", timeOf(t.checkedAt) || "never")),
    devSetting(t.note || `The server's tuning for ${DEVICE.os} (${DEVICE.tuningFile}) sets this ${DEVICE.word}'s levels' cut-offs, the keyword lists, the episode window and the scan interval. A setting changed here wins over it until Reset tuning. Asked on the first sync after Sunshine starts, then once a day.`,
      button(ui.busy.tuning ? "Asking…" : "Sync now", syncNow, { prominent: false, compact: true, disabled: !!ui.busy.tuning })),
    t.json ? h("details", { id: "tuning-json", open: ui.jsonOpen || false, ontoggle: (e) => { ui.jsonOpen = e.target.open; } },
      h("summary", {}, "Show the JSON"), h("pre", { class: "log" }, t.json)) : null,
    errorText(ui.errors.tuning));
}

// Test mode (since 1.6.0 on iOS): for 60 minutes test words count as flags, on top of real monitoring.
function testModeCard() {
  const s = ui.status;
  const until = s.testMode && s.testUntil ? Date.parse(s.testUntil) : 0;
  const run = async (method) => {
    ui.errors.test = null; ui.busy.test = true; render();
    try { await api(method, "/v1/test-mode"); } catch (e) { ui.errors.test = message(e); }
    ui.busy.test = false;
    await refreshStatus(); render();
  };
  let body;
  if (until > Date.now()) {
    const left = Math.max(0, Math.round((until - Date.now()) / 1000));
    const clock = `${Math.floor(left / 60)}:${String(left % 60).padStart(2, "0")}`;
    body = [
      chipRow(h("span", { class: "mono", "aria-label": `${Math.floor(left / 60)} minutes left` }, `${clock} left`), chip("Active", "sage")),
      footnote("Open a page with the word “dog” or example.com. You get an email marked as a test; your partners don’t."),
      button("End test", () => run("DELETE"), { prominent: false, compact: true, disabled: ui.busy.test }),
    ];
  } else {
    body = [
      h("p", {}, "The word “dog” or example.com on screen counts as a flag for 60 minutes. Real monitoring keeps running."),
      button(ui.busy.test ? "…" : "Try a test", () => run("POST"), { compact: true, disabled: ui.busy.test }),
    ];
  }
  return h("section", { class: "card" }, cardLabel("Test mode", "flask"), body, errorText(ui.errors.test));
}

// One Developer number: the override when set, else what's in force (the server's tuning or the built-in value).
function devValue(key) {
  const s = ui.status;
  const d = s.developer && s.developer[key];
  return d !== null && d !== undefined ? d : s.effective ? s.effective[key] : undefined;
}

function devStepper(label, key, { min, max, step, unit = "", format, fixed }) {
  const v = Number(devValue(key));
  const clamp = (x) => Math.min(max, Math.max(min, Math.round(x / step) * step));
  const text = format ? format(v) : `${fixed ? v.toFixed(fixed) : v}${unit}`;
  const set = (x) => setDeveloper({ [key]: fixed ? Number(clamp(x).toFixed(fixed)) : clamp(x) });
  return stepper(label, text, { onMinus: () => set(v - step), onPlus: () => set(v + step), minusDisabled: v <= min, plusDisabled: v >= max });
}

function pipelineCard() {
  const s = ui.status;
  const mode = devValue("stage2Mode") || "flags";
  const model = devValue("stage2Model") || "freepik";
  const modeNote = {
    off: "Marqo alone scores photos; it can't reach urgent by itself, so only keywords and test hits can. The closer-look model is freed.",
    flags: "A closer look when Marqo's score or the skin share passes its gate, within the budget; a spot the closer look keeps calling neutral waits longer each time. With Freepik's neutral rule on, a photo the Sunshine vision add-on flags gets one too (below). Default.",
    always: "A closer look at every newly scored photo, within the budget. The most thorough and the most CPU.",
  }[mode];
  const modelNote = {
    freepik: "Freepik (EVA02, 448 px, int8): neutral, low (suggestive), medium and high. About 2 s a look on a laptop; the installer has it. Default.",
    mobilenet: "MobileNet (224 px): about 10 ms a look, but its \"sexy\" class is weak on swimwear, so Medium and High catch less. Downloaded from your server when chosen.",
  }[model];
  return devCard("Detection pipeline", "layers",
    devSetting(modeNote,
      h("div", { class: "stack s8" }, h("span", {}, "Closer look"),
        segmented("Closer look", [["off", "Off"], ["flags", "Flags"], ["always", "Every"]], mode, (v) => setDeveloper({ stage2Mode: v })))),
    mode !== "off" ? devSetting(modelNote,
      h("div", { class: "stack s8" }, h("span", {}, "Closer-look model"),
        segmented("Closer-look model", [["freepik", "Freepik"], ["mobilenet", "MobileNet"]], model, (v) => setDeveloper({ stage2Model: v })))) : null,
    devSetting("The Sunshine vision add-on on Marqo counts as suggestive on Medium and High at its own cut-offs (review 0.60 and urgent 0.80 unless the server's tuning moves them), unless Freepik's neutral rule overrules it (below). Only when the Marqo model has it. Default: on.",
      toggle("Sunshine vision add-on", devValue("suggestiveHead") !== false, (on) => setDeveloper({ suggestiveHead: on }))),
    mode !== "off" && model === "freepik" ? devSetting("When Freepik's closer look calls a photo neutral, the Sunshine vision add-on's swimwear, underwear or revealing flag on it counts for nothing, and so does its flag for the next 30 s on any photo at the same place on screen that gets no closer look of its own; Freepik's own scores count as before. On Medium and High a photo the add-on flags gets a closer look within the per-minute budget, except at a place where Freepik overruled the add-on in the last 30 s. Freepik only. Default: on.",
      toggle("Freepik's neutral overrules", devValue("neutralOverrules") !== false, (on) => setDeveloper({ neutralOverrules: on }))) : null,
    mode !== "off" && model === "freepik" && devValue("neutralOverrules") !== false ? devSetting("Freepik's neutral score from which it overrules the add-on. Lower overrules more of its flags; higher, fewer. Default: 0.95.",
      devStepper("Overrules from", "neutralOverrulesFrom", { min: 0.5, max: 1, step: 0.01, fixed: 2 })) : null,
    mode !== "off" && model === "freepik" ? devSetting(`The head reads what Freepik's closer look saw and says whether it agrees with a flag. Off, it only writes its verdict in the log and the uploads; on, a flag it disagrees with isn't reported (Medium and High). Head: ${s.stats.head || "none"}. Default: off.`,
      toggle("Head can drop flags", devValue("headVeto") === true, (on) => setDeveloper({ headVeto: on }))) : null,
    devSetting("Writes a log line for every newly scored photo: Marqo's score, the Sunshine vision add-on's three outputs, the skin share, the closer look's verdict and the head's when they ran, and the score that counted. Numbers only, never pixels or text; about one line per new photo on screen. Default: off.",
      toggle("Log every region", devValue("logRegions") === true, (on) => setDeveloper({ logRegions: on }))),
    mode === "flags" ? devSetting("Marqo's score that sends a photo for a closer look. Lower looks at more photos (more CPU); higher looks at fewer. Default: 0.15.",
      devStepper("Marqo gate", "marqoGate", { min: 0.05, max: 1, step: 0.05, fixed: 2 })) : null,
    mode === "flags" ? devSetting("The share of skin-coloured pixels that sends a photo for a closer look (swimwear and partial nudity often score low on Marqo). Default: 0.35.",
      devStepper("Skin gate", "skinGate", { min: 0.05, max: 1, step: 0.05, fixed: 2 })) : null,
    mode === "flags" ? devSetting("A Marqo hit also waits out a spot's back-off (10 s up to 60 s while the closer look keeps calling it neutral), as the skin cue does. Saves CPU on borderline video; a spot already called neutral that turns explicit without Marqo rising is looked at up to 60 s later. Default: off.",
      toggle("Back off on Marqo hits", !!devValue("backoffMarqoHits"), (on) => setDeveloper({ backoffMarqoHits: on }))) : null,
    mode !== "off" ? devSetting("At most this many closer looks a minute; past that a photo counts on Marqo alone. Default: 6.",
      devStepper("Closer looks a minute", "stage2PerMinute", { min: 1, max: 60, step: 1 })) : null,
    mode !== "off" ? devSetting("The closer-look model stays loaded this long after its last look. Loading it again costs about a look's CPU; staying loaded costs its memory (about 150 MB for Freepik). Default: 60 s.",
      devStepper("Keep it loaded", "keepLoadedSeconds", { min: 10, max: 600, step: 10, unit: " s" })) : null,
    h("div", { class: "divider" }),
    devSetting("Time between scans. Shorter catches brief content sooner and costs more CPU while the screen changes (a video); Battery Saver makes it twice as long. Default: 5 s.",
      devStepper("Scan every", "sampleIntervalSeconds", { min: 2, max: 30, step: 1, unit: " s" })),
    devSetting("On-screen text is read at most this often, when the screen has changed. About 0.6 s of CPU a read. Default: 30 s.",
      devStepper("Read text every", "ocrIntervalSeconds", { min: 5, max: 300, step: 5, unit: " s" })),
    devSetting("A new window title (a new page) brings the read forward, but no sooner than this after the last one. Default: 10 s.",
      devStepper("After a new title", "ocrTitleSeconds", { min: 0, max: 120, step: 5, unit: " s" })),
    devSetting("With no photo on screen, the window in front is scored this often (drawings don't look like photos). 0 never does. Default: 30 s.",
      devStepper("Check the window every", "windowCheckSeconds", { min: 0, max: 300, step: 10, format: (v) => (v === 0 ? "Never" : `${v} s`) })),
    errorText(ui.errors.dev));
}

function cutOffsCard() {
  const s = ui.status;
  const dev = s.developer || {};
  const o = dev.thresholds;
  const eff = (s.effective && s.effective.thresholds) || { digest: 0.6, urgent: 0.9 };
  const round = (v) => Math.round(Math.min(1, Math.max(0, v)) * 100) / 100;
  const setDigest = (v) => { const d = round(v); setDeveloper({ thresholds: { digest: d, urgent: Math.max(o.urgent, d) } }); };
  const setUrgent = (v) => { const u = round(v); setDeveloper({ thresholds: { digest: Math.min(o.digest, u), urgent: u } }); };
  const windowOn = dev.episodeWindowSeconds !== null && dev.episodeWindowSeconds !== undefined;
  const win = windowOn ? dev.episodeWindowSeconds : (s.effective ? s.effective.windowSeconds : 120);
  const resetEpisodes = async () => {
    try { await api("POST", "/local/episodes/reset"); ui.busy.episodes = true; } catch (e) { ui.errors.dev = message(e); }
    render();
    setTimeout(() => { ui.busy.episodes = false; render(); }, 2000);
  };
  return devCard("Cut-offs and episodes", "sliders",
    devSetting("Uses these instead of the server's sensitivity. At or above Concerning a scan goes in the next report; at or above Urgent it warns you and emails your partners right away. Default: off.",
      toggle("Override cut-offs", !!o, (on) => setDeveloper({ thresholds: on ? { digest: eff.digest, urgent: eff.urgent } : null })),
      o ? stepper("Concerning from", two(o.digest), { onMinus: () => setDigest(o.digest - 0.05), onPlus: () => setDigest(o.digest + 0.05), minusDisabled: o.digest <= 0, plusDisabled: o.digest >= 1 }) : null,
      o ? stepper("Urgent from", two(o.urgent), { onMinus: () => setUrgent(o.urgent - 0.05), onPlus: () => setUrgent(o.urgent + 0.05), minusDisabled: o.urgent <= 0, plusDisabled: o.urgent >= 1 }) : null),
    devSetting(`Flags closer together than this share one event for your partners (emails); the warning on this ${DEVICE.word} doesn't wait for it. 0 sends an event for every flag. Default: off (120 s).`,
      toggle("Override episode window", windowOn, (on) => setDeveloper({ episodeWindowSeconds: on ? win : null })),
      windowOn ? stepper("Episode window", win === 0 ? "Every flag" : `${win} s`, {
        onMinus: () => setDeveloper({ episodeWindowSeconds: Math.max(0, win - 30) }),
        onPlus: () => setDeveloper({ episodeWindowSeconds: Math.min(600, win + 30) }),
        minusDisabled: win <= 0, plusDisabled: win >= 600,
      }) : null),
    devSetting("A scan at Urgent with no other at Urgent within about 13 s isn't reported, so something gone within 5 s stays off the report; Sunshine looks again 5 s later, so what stays on screen confirms itself. Default: on.",
      toggle("Urgent needs two captures", devValue("urgentNeedsTwo") !== false, (on) => setDeveloper({ urgentNeedsTwo: on }))),
    devSetting("A scan at the concerning level with no other flagged scan within about 13 s isn't reported, so something gone by the next look stays off the report; Sunshine looks again 5 s later, and only a scan 5 s after the first confirms it. Default: on.",
      toggle("Concerning needs two captures", devValue("reviewNeedsTwo") !== false, (on) => setDeveloper({ reviewNeedsTwo: on }))),
    devSetting("Only the next look confirms a held scan: a scan under the concerning level in between drops the hold, so flagged, clean, flagged isn't reported. Off, any two flagged scans within about 13 s pair. Default: on.",
      toggle("Next capture confirms", devValue("nextCaptureConfirms") !== false, (on) => setDeveloper({ nextCaptureConfirms: on }))),
    devSetting("Puts Sunshine Shield up now as a test: it covers every screen and mutes the sound, and nothing goes on your report. Test mode's dog raises it the same way when Sunshine Shield is on.",
      button("Raise Sunshine Shield now", async () => {
        try { await api("POST", "/local/shield/test"); } catch (e) { ui.errors.dev = message(e); render(); }
      }, { prominent: false, compact: true })),
    devSetting("Forgets running episodes, so the next flag sends an event.",
      button(ui.busy.episodes ? "Episodes reset" : "Reset episodes", resetEpisodes, { prominent: false, compact: true, disabled: ui.busy.episodes })),
    errorText(ui.errors.dev));
}

function modelsCard() {
  const s = ui.status;
  const models = s.models || [];
  const describe = (m) => {
    const where = m.source === "server" ? `from the server, ${m.version}` : m.source === "installer" ? "the installer's copy" : "not checked yet";
    return m.note ? `${where}\n${m.note}` : where;
  };
  const check = async () => {
    ui.busy.models = JSON.stringify(models.map((m) => m.note));
    render();
    try { await api("POST", "/local/models/check"); } catch (e) { ui.errors.models = message(e); ui.busy.models = null; }
    render();
  };
  if (ui.busy.models && JSON.stringify(models.map((m) => m.note)) !== ui.busy.models) ui.busy.models = null;
  const del = async () => {
    const ok = await confirmDestructive("Delete downloaded models?", "Sunshine goes back to the installer's copies until the next check.", "Delete");
    if (!ok) return;
    for (const m of models) {
      try { await api("POST", "/local/models/delete", { slot: m.slot }); } catch (e) { ui.errors.models = message(e); }
    }
    await refreshStatus(); render();
  };
  return devCard("Models", "box",
    models.map((m) => readout(m.title, describe(m))),
    devSetting("From your server, checked against its SHA-256 before it's used; until then, the installer's copies. A newer version downloads by itself on the first sync after Sunshine starts, then once a day.",
      h("div", { class: "btnrow" },
        button(ui.busy.models ? "Checking…" : "Check now", check, { prominent: false, compact: true, disabled: !!ui.busy.models }),
        button("Delete downloads", del, { prominent: false, compact: true, disabled: !models.some((m) => m.source === "server") }))),
    devSetting(`Lets the next download use a metered connection (a phone hotspot, a capped plan). ${s.metered ? "This connection is metered." : ""} Default: off.`.replace("  ", " "),
      toggle("Download on metered connections", !!(s.developer && s.developer.meteredDownloads), (on) => setDeveloper({ meteredDownloads: on }))),
    errorText(ui.errors.models));
}

function toolsCard() {
  const send = async () => {
    ui.busy.report = true; ui.devResult = null; render();
    try {
      await api("POST", "/v1/reports/send-now");
      ui.devResult = "Report sent";
    } catch (e) {
      ui.devResult = e.status === 409 ? "No confirmed partner yet" : e.status === 429 ? "Wait 10 minutes after the last report" : "Couldn't send. Try again.";
    }
    ui.busy.report = false; render();
  };
  const resetTuning = async () => {
    const ok = await confirmDestructive("Reset tuning?", null, "Reset tuning");
    if (!ok) return;
    try { await api("POST", "/local/developer/reset-tuning"); } catch (e) { ui.errors.dev = message(e); }
    await refreshStatus(); render();
  };
  const reset = async () => {
    const ok = await confirmDestructive("Reset Sunshine?", "You'll be signed out, and your partners will be told.", "Reset");
    if (!ok) return;
    try { await api("POST", "/local/reset"); } catch (e) { ui.errors.dev = message(e); }
    forgetAccount(); ui.route = "signin";
    await refreshStatus(); render();
  };
  const dev = ui.status.developer || {};
  return devCard("Tools", "wrench",
    devSetting("Sends each scan that reaches Concerning, with its scores, to your server's private store, for checking false alarms. At most one every 10 seconds. Only developer accounts. Default: off.",
      toggle("Upload flagged captures", !!dev.uploadFlagged, (on) => setDeveloper({ uploadFlagged: on }))),
    devSetting(ui.devResult || "Sends your partners the report now instead of at its time. Once every 10 minutes.",
      button(ui.busy.report ? "Sending…" : "Send report now", send, { prominent: false, compact: true, disabled: ui.busy.report })),
    devSetting("Everything under Detection pipeline and Cut-offs and episodes goes back to the server's tuning, or the built-in default where it sets nothing.",
      button("Reset tuning", resetTuning, { prominent: false, compact: true })),
    devSetting(`Signs out and clears this ${DEVICE.word}'s Sunshine data, back to the welcome screen.`,
      button("Reset onboarding", reset, { prominent: false, compact: true })));
}

// MARK: - Loop

// What the page shows from a status poll. Redrawing only when it changes keeps clicks from landing on a node that's
// being replaced. Pages with live values (Developer, Diagnostics, the log) redraw when any of it changes; a running
// test's countdown, every poll.
function visibleSignature(s) {
  if (!s) return "";
  const page = ui.stack[ui.stack.length - 1];
  if (s.testMode) return JSON.stringify(s) + Date.now();
  if (s.signedIn && s.onboardingComplete && ["developer", "diagnostics", "log"].includes(page)) return JSON.stringify(s);
  return JSON.stringify([s.signedIn, s.onboardingComplete, s.signIn, s.paused, s.capturing, s.accessibility, s.stats.outputs, s.stats.healthy, s.server, s.testMode, s.sync, s.developer]);
}

let wasSignedIn = null;
let shown = null;
// A click on the review notification: a new window opens on #reports, and one already open follows the agent's
// `reportsAsk` going up.
let wantReports = location.hash === "#reports";
if (wantReports) history.replaceState(null, "", location.pathname);
let reportsAsk = null;
async function tick() {
  try {
    await poll();
  } catch (e) {
    console.error(e);
  }
  const s = ui.status;
  const waiting = s && s.signIn && s.signIn.awaitingBrowser && !s.signedIn;
  setTimeout(tick, waiting ? 1000 : document.hidden ? 15000 : 3000);
}

async function poll() {
  const page = ui.stack[ui.stack.length - 1];
  await refreshStatus(page === "diagnostics" || page === "log");
  const s = ui.status;
  if (s && s.signedIn && wasSignedIn !== true) {
    if (!s.onboardingComplete && !GUIDED.includes(ui.route)) ui.route = "how";
    // The next page shows at once; partners and settings fill in when they arrive.
    loadAccount().then(render);
  }
  if (s && !s.signedIn && wasSignedIn === true) {
    // Signed out elsewhere (another device removed this one, or the token was revoked).
    ui.route = "signin"; forgetAccount();
  }
  const changed = s && wasSignedIn !== s.signedIn;
  if (s) wasSignedIn = s.signedIn;
  if (s && typeof s.reportsAsk === "number") {
    if (reportsAsk !== null && s.reportsAsk > reportsAsk) wantReports = true;
    reportsAsk = s.reportsAsk;
  }
  if (s && wantReports) {
    wantReports = false;
    if (s.signedIn && s.onboardingComplete) openReports();
  }
  // Don't redraw under an open dialog, while the user is typing, or under a finger or button held down: a redraw
  // replaces the button, and a tap that straddles it never becomes a click (Android, where Developer redraws on every
  // poll while monitoring runs).
  const typing = document.activeElement && ["INPUT", "SELECT"].includes(document.activeElement.tagName) && document.activeElement.type !== "checkbox";
  const sig = visibleSignature(s) + (ui.errors.agent || "");
  if ((changed || sig !== shown) && !document.querySelector("dialog[open]") && !typing && !pressing) {
    shown = sig;
    render();
  }
}

let pressing = false;
document.addEventListener("pointerdown", () => { pressing = true; }, true);
for (const type of ["pointerup", "pointercancel"]) {
  document.addEventListener(type, () => { setTimeout(() => { pressing = false; }, 0); }, true);
}
document.addEventListener("visibilitychange", () => {
  if (document.hidden || !ui.status || !ui.status.signedIn) return;
  loadAccount().then(render);
  if (ui.stack[ui.stack.length - 1] === "reports") loadReports().then(render);
});
document.addEventListener("keydown", (e) => {
  // Alt+Left or Backspace outside a field goes back, as a browser would.
  const inField = document.activeElement && ["INPUT", "SELECT", "TEXTAREA"].includes(document.activeElement.tagName);
  if ((e.altKey && e.key === "ArrowLeft") || (e.key === "Backspace" && !inField)) {
    if (ui.status && ui.status.signedIn && ui.status.onboardingComplete && ui.stack.length > 1) { e.preventDefault(); pop(); }
  }
});
tick();
