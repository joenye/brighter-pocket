// The companion's window: what to show for what src/main.rs says. Nothing is decided here but
// which step is next; the player's password passes through once and is not kept.
"use strict";
const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const $ = (query) => document.querySelector(query);
const $$ = (query) => [...document.querySelectorAll(query)];

const STEPS = [["computer", "This PC"], ["device", "iPhone or iPad"], ["account", "Apple Account"], ["install", "Install"], ["play", "Play"]];
const MINUTE = 60_000;
const state = { step: "computer", driver: null, devices: [], udid: null, picked: null, account: null, installed: {}, done: false, busy: false, away: 0, looked: 0, askedApple: 0, askedNewer: 0, asked: new Set(), pairing: new Set(), developerMode: {} };

const device = () => state.devices.find((d) => d.udid === state.udid);
// The one going on with stays chosen while it is unplugged: another never takes its place unasked.
const pick = (d) => { if (d) { state.udid = d.udid; state.picked = d; } };
const ready = (d) => Boolean(d && d.supported && d.trust === "trusted" && d.enoughSpace !== false);
// Pocket installed from here on the chosen device, still there and not about to stop opening.
const current = () => Boolean(state.done && state.installed[state.udid] && !state.installed[state.udid].renewalDue);
const finished = { computer: () => state.driver === true, device: () => ready(device()), account: () => Boolean(state.account), install: current, play: () => false };
// A step opens once every one before it is finished; Play, once Pocket is installed.
const stepsBefore = (step) => STEPS.slice(0, STEPS.findIndex(([id]) => id === step)).map(([id]) => id);
const canOpen = (step) => stepsBefore(step).every((id) => finished[id]());
// The first step before the open one that no longer holds. A device that is only unplugged is waited for where the
// player is, and Play needs none of them while Pocket is current.
const lost = () => state.step === "play" && current() ? undefined
  : stepsBefore(state.step).find((id) => !finished[id]() && !(id === "device" && state.picked && !device()) && !(id === "computer" && state.away < 2));
const day = (seconds) => new Date(seconds * 1000).toLocaleDateString(undefined, { weekday: "long", day: "numeric", month: "long" });

function element(tag, properties = {}, ...children) {
  const made = Object.assign(document.createElement(tag), properties);
  made.append(...children);
  return made;
}

function go(step) {
  state.step = step;
  draw();
  $(`section[data-step="${step}"] h1`).scrollIntoView();
  if (step === "account" && !state.account) $(($("#email").value ? "#password" : "#email")).focus();
}

function draw() {
  $("#steps").replaceChildren(...STEPS.map(([id, name], index) => {
    const button = element("button", { disabled: state.busy || (!canOpen(id) && id !== state.step), onclick: () => go(id) },
      element("span", { className: "dot", textContent: finished[id]() ? "\u2713" : index + 1 }), name);
    if (id === state.step) button.setAttribute("aria-current", "step");
    return element("li", { className: finished[id]() ? "done" : "" }, button);
  }));
  for (const section of $$("section")) section.classList.toggle("shown", section.dataset.step === state.step);
  $("#start-over").disabled = state.busy;
  const now = device(), before = state.installed[state.udid], name = now?.name ?? state.picked?.name ?? before?.deviceName ?? "your device";
  // Signed with another account it is another app to iOS, beside the one that is there.
  const another = Boolean(before && state.account?.bundleId && before.bundleId !== state.account.bundleId), renews = before && !another;
  const when = {
    driver: state.driver === true, "no-driver": state.driver === false, "signed-in": Boolean(state.account), "signed-out": !state.account,
    developerModeOff: state.developerMode[state.udid] === false, free: Boolean(before?.free),
  };
  for (const part of $$("[data-when]")) part.hidden = !when[part.dataset.when];
  for (const button of $$("[data-next]")) button.disabled = !{ driver: state.driver, device: ready(now), account: state.account }[button.dataset.next];
  for (const word of $$(".kind")) word.textContent = now?.kind ?? "iPhone or iPad";
  drawDevices();
  if (state.account) {
    $("#who").textContent = state.account.email;
    $("#team").textContent = `Signing as ${state.account.team}`;
  }
  $("#install-title").textContent = $("#install").textContent = renews ? "Renew Pocket" : "Install Pocket";
  $("#install").disabled = state.busy || !ready(now);
  $("#install-text").textContent = !ready(now) && !state.busy ? `Connect ${name} with a cable and unlock it to go on.`
    : renews ? `Signs Pocket ${state.version} again and installs it over the one on ${name}. The game and your settings stay.`
    : `Signs Pocket ${state.version} with your Apple Account and installs it on ${name}. It takes a minute or two.`;
  $("#another").hidden = !another;
  $("#another").textContent = `The Pocket on ${name} was signed with a different Apple Account. This adds a second one, which downloads the game again. To renew the one you have, sign in with the account you used before.`;
  for (const part of $$(".stop, .working")) part.hidden = !state.busy;
  if (before) {
    $("#installed-title").textContent = `Pocket ${before.version} is on ${before.deviceName}`;
    $("#installed-text").textContent = `It opens until ${day(before.expires)}.`;
    $("#renew-text").textContent = before.free
      ? "With a free Apple Account, Apple's signature lasts 7 days. Come back here once a week and choose Renew Pocket. The game and your settings stay."
      : "Come back here before then and choose Renew Pocket. The game and your settings stay.";
  }
  $("#renewals").replaceChildren(...Object.values(state.installed).filter((i) => i.renewalDue && !state.busy).map((i) =>
    element("div", { className: "card" }, element("div", {},
      element("b", { className: "warn", textContent: i.ended ? `Pocket no longer opens on ${i.deviceName}` : `Pocket stops opening on ${i.deviceName} on ${day(i.expires)}` }),
      element("p", { textContent: "Connect it, then choose Renew Pocket. The game stays." })))));
}

function drawDevices() {
  const away = state.picked && !device() ? [{ ...state.picked, away: true }] : [];
  const cards = [...away, ...state.devices].map((d) => {
    const says = !d.supported ? `iOS ${d.ios} is too old. Pocket needs iOS 17 or later.`
      : d.away ? "Not connected."
      : d.trust === "locked" ? "Unlock it to go on."
      : d.trust !== "trusted" ? "Unlock it, tap Trust when it asks, and type its passcode."
      : d.enoughSpace === false ? "Pocket and the game need about 2 GB free. Free up some space."
      : d.developerMode === false ? "Ready. You'll turn on Developer Mode after the install." : "Ready";
    const card = element("button", { className: "card", type: "button", onclick: () => { pick(d); draw(); } },
      element("span", { className: ready(d) && !d.away ? "tick" : "wait", hidden: !d.supported || d.enoughSpace === false }),
      element("div", {}, element("b", { textContent: d.name }), element("p", { textContent: `${d.kind}, iOS ${d.ios}. ${says}` })));
    card.setAttribute("aria-pressed", String(d.udid === state.udid));
    return card;
  });
  if (!cards.length) cards.push(element("div", { className: "card" }, element("span", { className: "wait" }),
    element("div", {}, element("b", { textContent: "Looking for your iPhone or iPad" }),
      element("p", { textContent: "Not showing up? Unlock it, then unplug it and plug it back in, straight into the PC. Some cables only charge: try another." }))));
  // Only when it changed: a redraw would take the focus from under the keyboard.
  const list = $("#device-list"), next = element("div", {}, ...cards);
  if (list.innerHTML !== next.innerHTML) list.replaceChildren(...next.childNodes);
}

// Every two seconds, one at a time: what is connected, and the questions only it can be asked.
async function watch() {
  if (!state.busy) {
    const found = await invoke("devices").catch(() => null);
    if (found) {
      state.driver = found.driver;
      state.away = found.driver ? 0 : state.away + 1;   // (once can be the driver starting again)
      state.devices = found.devices;
      if (!device() && !state.picked) state.udid = (found.devices.find(ready) ?? found.devices[0])?.udid ?? null;
      // As last told: it turns on with a restart, and there is still a Turn On to tap after it.
      for (const d of found.devices) if (d.developerMode !== null) state.developerMode[d.udid] = d.developerMode;
      const now = device();
      // One question at a time, and after a Don't Trust none until the device is connected again.
      for (const udid of state.pairing) if (!found.devices.some((d) => d.udid === udid)) state.pairing.delete(udid);
      if (now?.supported && now.trust === "notYet" && state.step === "device" && !state.pairing.has(now.udid)) {
        state.pairing.add(now.udid);
        invoke("pair", { udid: now.udid }).then((trusted) => { if (!trusted) state.pairing.delete(now.udid); }, show);
      }
      if (now?.developerMode === false && !state.asked.has(now.udid)) {
        state.asked.add(now.udid);
        invoke("show_developer_mode", { udid: now.udid }).catch(() => state.asked.delete(now.udid));
      }
      goBack();
    }
    if (Date.now() - state.looked > 10 * MINUTE) await look(false);
  }
  setTimeout(watch, 2000);
}

// To the first step that no longer holds, when there is one: the window never goes on from what was true before.
function goBack() {
  const step = !state.busy && !$("dialog[open]") && lost();
  if (step) go(step); else draw();
}

// What the device and the driver don't say by themselves, looked at again: where Pocket is and until when, whether
// Apple still takes the sign-in (`apple`: only as the player comes back), and whether there is a newer companion.
async function look(apple) {
  if (state.busy) return;
  const now = Date.now(), account = Boolean(apple && state.account);
  state.looked = now;
  if (account) state.askedApple = now;
  const signedIn = state.account, found = await invoke("look", { account }).catch(() => null);
  if (found && !state.busy) {
    state.installed = found.installed;
    if (!found.signedIn && state.account === signedIn) state.account = null;
    goBack();
  }
  if (now - state.askedNewer > 360 * MINUTE) {
    state.askedNewer = now;
    showNewer(await invoke("newer").catch(() => null));
  }
}
function showNewer(version) {
  $("#newer").hidden = !version;
  $("#newer b").textContent = `Version ${version} is out`;
}

// What a problem's details may quote and nobody else should see: an email, and the Windows user's name in a path.
const withoutNames = (text) => text.replace(/[^\s@<>"'(),;:=]+@[^\s@<>"'(),;:=]+\.[a-z]+/gi, "(email)").replace(/([a-z]:[\\/]+Users[\\/]+)[^\\/"\n]+/gi, "$1(name)");

function show(problem) {
  if (problem.signedOut) state.account = null;
  draw();
  if (problem.cancelled || $("#problem").open) return;
  const title = problem.title ?? "That didn't work", detail = problem.detail ?? String(problem);
  $("#problem h2").textContent = title;
  $("#problem p").textContent = problem.advice ?? "Try again.";
  $("#problem pre").textContent = withoutNames(`${title}\nBrighter Pocket Companion ${state.version} for Windows\n${detail}`);
  $("#problem details").open = false;
  const other = STEPS.find(([id]) => id === problem.step && id !== state.step), button = $("#problem-step");
  button.hidden = !other;
  if (other) {
    button.textContent = `Go to ${other[1]}`;
    button.onclick = () => { $("#problem").close(); go(other[0]); };
  }
  $("#problem").showModal();
}

// A question from Apple, on the way: one answer, whichever way the box closes.
listen("question", ({ payload: q }) => {
  const box = $("#question"), form = box.querySelector("form");
  let given = { kind: "cancel" };
  const give = (answer) => { given = answer; box.close(); };
  const other = (text, answer) => element("button", { type: "button", className: "link", textContent: text, onclick: () => give(answer) });
  const buttons = (text) => element("div", { className: "row" }, element("button", { type: "button", textContent: "Cancel", onclick: () => box.close() }),
    text ? element("button", { className: "primary", textContent: text }) : "");
  form.onsubmit = null;
  if (q.kind === "code") {
    const code = element("input", { className: "code", inputMode: "numeric", maxLength: 7, autocomplete: "one-time-code", required: true });
    code.setAttribute("aria-label", "Code");
    const texts = q.numbers.map((n) => other(`Text a code to the number ending ${n.ending}`, { kind: "text", value: n.id }));
    form.replaceChildren(
      element("h2", { textContent: q.choose ? "How should Apple send your code?" : "Enter the code from Apple" }),
      q.problem ? element("p", { className: "warn", textContent: "That didn't work. Try again, or get the code another way." }) : "",
      element("p", { textContent: q.choose ? "Choose one:" : q.byText ? "Apple texted it to you." : "Tap Allow on your iPhone, iPad or Mac to see it." }),
      q.choose ? "" : code,
      element("div", { className: "others" }, ...(q.choose || q.byText ? [other("Show it on my devices", { kind: "devices" })] : []),
        ...(q.choose ? [] : [other("Send a new code", { kind: "resend" })]), ...texts),
      buttons(q.choose ? null : "Continue"));
    form.onsubmit = (event) => { event.preventDefault(); give({ kind: "code", value: code.value }); };
  } else if (q.kind === "team") {
    const choices = q.teams.map((t, i) => element("label", { className: "choice" }, element("input", { type: "radio", name: "team", value: t.id, checked: i === 0 }), t.name));
    form.replaceChildren(element("h2", { textContent: "Which team should sign Pocket?" }), ...choices, buttons("Continue"));
    form.onsubmit = (event) => { event.preventDefault(); give({ kind: "team", value: form.querySelector(":checked").value }); };
  } else {
    const choices = q.certificates.map((c) => element("label", { className: "choice" }, element("input", { type: "radio", name: "certificate", value: c.serial, required: true }),
      c.computer ? `${c.name} (${c.computer})` : c.name));
    form.replaceChildren(element("h2", { textContent: "Your account has all the certificates Apple allows" }),
      element("p", { textContent: "Choose one to remove so Pocket can have its own. Apps signed with it stop opening until they're signed again." }),
      ...choices, buttons("Remove and Continue"));
    form.onsubmit = (event) => { event.preventDefault(); give({ kind: "certificates", value: [form.querySelector(":checked").value] }); };
  }
  box.onclose = () => invoke("answer", { answer: given });
  box.showModal();
  form.querySelector("input")?.focus();
});

function progress(box, text, fraction) {
  box.querySelector("p").textContent = text;
  const bar = box.querySelector("progress");
  if (fraction === null) bar.removeAttribute("value"); else bar.value = fraction;
}
listen("progress", ({ payload: { stage, fraction } }) => progress($("#progress"),
  { signing: "Signing Pocket with your Apple Account\u2026", copying: "Copying Pocket\u2026", finishing: "Finishing\u2026" }[stage], fraction));
listen("driver", ({ payload: { stage, fraction } }) => {
  progress($("#driver-progress"), { downloading: "Downloading from Apple\u2026", installing: "Installing. Choose Yes when Windows asks\u2026", starting: "Starting Apple's driver\u2026" }[stage], fraction);
  // Once Apple's installer runs, its own window is where to stop it.
  $("#driver-progress .stop").hidden = stage !== "downloading";
});

async function busy(work) {
  state.busy = true;
  draw();
  // (a question still open when the work ends was given up: nobody waits for its answer)
  const over = () => { state.busy = false; $("#question").close(); };
  try { return await work(); } catch (problem) { over(); show(problem); } finally { over(); draw(); }
}

$("#get-driver").onclick = async () => {
  $("#driver-start").hidden = true;
  $("#driver-progress").hidden = false;
  progress($("#driver-progress"), "Downloading from Apple\u2026", 0);
  await busy(async () => {
    await invoke("install_driver");
    Object.assign(state, { driver: true, away: 0 });
    go("device");
  });
  $("#driver-progress").hidden = true;
  $("#driver-start").hidden = false;
};
$("#sign-in").onsubmit = async (event) => {
  event.preventDefault();
  const button = $("#sign-in-button"), password = $("#password").value;
  button.disabled = true;
  button.textContent = "Signing In\u2026";
  await busy(async () => {
    state.account = await invoke("sign_in", { email: $("#email").value, password, server: $("#server").value });
    state.askedApple = Date.now();
    go("install");
  });
  $("#password").value = "";
  button.disabled = false;
  button.textContent = "Sign In";
};
$("#sign-out").onclick = () => invoke("sign_out").then(() => { state.account = null; $("#email").value = ""; draw(); }, show);
$("#fresh").onclick = () => invoke("start_fresh").then(() => { $("#fresh").textContent = "Done. Now sign in again."; }, show);
$("#install").onclick = async () => {
  pick(device());
  $("#progress").hidden = false;
  await busy(async () => {
    state.installed[state.udid] = await invoke("install", { udid: state.udid });
    state.done = true;
    go("play");
  });
  $("#progress").hidden = true;
};
$("#again").onclick = () => { state.done = false; state.picked = null; go("device"); };
// From the first step, with nothing taken as done. A sign-in that Apple still takes is kept: Sign Out is on its page.
$("#start-over").onclick = () => {
  Object.assign(state, { done: false, picked: null, udid: null, looked: 0 });
  state.asked.clear();
  state.pairing.clear();
  go("computer");
  look(true);
};
for (const stop of $$(".stop")) stop.onclick = () => invoke("cancel");
$("#copy").onclick = () => navigator.clipboard.writeText($("#problem pre").textContent).then(() => { $("#copy").textContent = "Copied"; });
$("#problem").onclose = () => { $("#copy").textContent = "Copy Bug Report"; };
for (const button of $$("[data-open]")) button.onclick = () => invoke("open", { page: button.dataset.open });
for (const button of $$("[data-next]")) button.onclick = () => {
  if (state.step === "device") pick(device());
  go(STEPS[STEPS.findIndex(([id]) => id === state.step) + 1][0]);
};
// A browser's keys and menu have no place here: loading the page again would lose where the player is.
addEventListener("keydown", (event) => { if (event.key === "F5" || (event.ctrlKey && ["r", "p", "f", "g"].includes(event.key.toLowerCase()))) event.preventDefault(); });
addEventListener("focus", () => { if (state.version && Date.now() - state.looked > 10_000) look(Date.now() - state.askedApple > 30 * MINUTE); });
addEventListener("contextmenu", (event) => { if (!event.target.closest("input, pre")) event.preventDefault(); });

// What is left to do on the phone, as both companions say it; bold is between two pairs of asterisks.
function phoneStep({ when, text }) {
  const step = element("li", {}, ...text.split("**").map((part, i) => i % 2 ? element("b", { textContent: part }) : part));
  if (when) step.dataset.when = when;
  if (when === "developerModeOff") step.append(" ", element("button", { className: "link", textContent: "Apple's guide", onclick: () => invoke("open", { page: "developer-mode" }) }));
  return step;
}

invoke("start").then((start) => {
  Object.assign(state, { version: start.version, installed: start.installed });
  $("#version").textContent = `Version ${start.version}`;
  $("#email").value = start.email ?? "";
  $("#server").value = start.server;
  $(".todo").replaceChildren(...start.onThePhone.map(phoneStep));
  draw();
  watch();
  look(false);
});
