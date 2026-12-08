// TAK Easy Server: setup wizard and control panel.
// Talks to the PowerShell engine through the native side (see src-tauri/src/main.rs).
// Without the native side (a plain browser), mock.js stands in so the screens can be previewed.
'use strict';

const T = window.__TAURI__;
const backend = T ? {
  real: true,
  invoke: (cmd, args) => T.core.invoke(cmd, args),
  listen: (event, handler) => T.event.listen(event, handler),
  openUrl: (url) => T.opener.openUrl(url),
  reveal: (path) => T.opener.revealItemInDir(path),
  save: (options) => T.dialog.save(options),
  open: (options) => T.dialog.open(options),
} : window.TesMock;

// ---------------------------------------------------------------------------
// Helpers

const $ = (selector, root = document) => root.querySelector(selector);
const esc = (value) => String(value ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const today = () => new Date().toISOString().slice(0, 10).replace(/-/g, '');

const lineHandlers = new Map();
backend.listen('engine-line', (event) => {
  const line = event.payload;
  const handler = lineHandlers.get(line.job);
  if (handler) handler(line);
});

let jobCounter = 0;
async function engine(args, { input, onLine } = {}) {
  const job = `job${++jobCounter}`;
  if (onLine) lineHandlers.set(job, onLine);
  try {
    return await backend.invoke('engine', { job, args, input: input ?? null });
  } finally {
    lineHandlers.delete(job);
  }
}

function toast(message, kind = '') {
  const node = document.createElement('div');
  node.className = `toast ${kind}`;
  node.textContent = message;
  $('#toast-root').appendChild(node);
  setTimeout(() => node.remove(), kind === 'error' ? 7000 : 3500);
}

function errorText(error) {
  return (error && (error.message || error)) ? String(error.message || error) : 'Something went wrong.';
}

function qrSvg(text) {
  const qr = window.qrcode(0, 'M');
  qr.addData(text);
  qr.make();
  return qr.createSvgTag({ cellSize: 6, margin: 2, scalable: true, alt: 'QR code', title: '' });
}

async function busy(button, label, task) {
  const original = button ? button.innerHTML : '';
  if (button) { button.disabled = true; button.innerHTML = `<span class="spinner"></span>${esc(label)}`; }
  try { return await task(); }
  finally { if (button && button.isConnected) { button.disabled = false; button.innerHTML = original; } }
}

// ---------------------------------------------------------------------------
// State

const state = {
  info: { version: '0.0.0', exe: '', resumed: false },
  status: null,
  mode: 'loading',          // loading | wizard | panel
  step: 'check',            // wizard step
  section: 'overview',      // panel section
  checks: null,
  addresses: null,
  choice: { serverName: 'TAK Easy Server', address: null, networkMode: 'Auto' },
  install: { running: false, steps: [], log: [], error: null, restart: false, done: false },
  users: null,
  devices: null,
  pollTimer: null,
};

const WIZARD = [
  { id: 'check', label: 'Check this PC' },
  { id: 'network', label: 'Name and network' },
  { id: 'install', label: 'Install' },
  { id: 'admin', label: 'Administrator' },
  { id: 'device', label: 'First device' },
];

const SECTIONS = [
  { id: 'overview', label: 'Overview', glyph: '◉' },
  { id: 'people', label: 'People and devices', glyph: '◎' },
  { id: 'maintenance', label: 'Maintenance', glyph: '⚙' },
];

// ---------------------------------------------------------------------------
// Start

async function boot() {
  try { state.info = await backend.invoke('app_info'); } catch { /* keep defaults */ }
  await refreshStatus();
  const s = state.status;
  if (!s || (!s.Installed && !s.PendingInstall)) {
    state.mode = 'wizard'; state.step = 'check';
  } else if (s.PendingInstall) {
    state.mode = 'wizard'; state.step = 'install';
    state.choice.serverName = s.ServerName || state.choice.serverName;
    render();
    runInstall();
    return;
  } else if (!s.AdminPasswordSet) {
    state.mode = 'wizard'; state.step = 'admin';
    if (!s.Running) startServerQuietly();
  } else {
    state.mode = 'panel';
  }
  render();
}

async function refreshStatus() {
  try { state.status = await engine(['status']); }
  catch (error) { state.status = null; state.statusError = errorText(error); }
  return state.status;
}

async function startServerQuietly() {
  try { state.status = await engine(['start']); render(); } catch (error) { toast(errorText(error), 'error'); }
}

function startPolling() {
  stopPolling();
  state.pollTimer = setInterval(async () => {
    if (state.mode !== 'panel' || document.hidden || $('.modal-backdrop')) return;
    await refreshStatus();
    renderPanelHead();
  }, 20000);
}
function stopPolling() { if (state.pollTimer) clearInterval(state.pollTimer); state.pollTimer = null; }

// ---------------------------------------------------------------------------
// Rendering: rail

function render() {
  renderRail();
  if (state.mode === 'wizard') { stopPolling(); renderWizard(); }
  else if (state.mode === 'panel') { renderPanel(); startPolling(); }
}

function renderRail() {
  const brand = `<div class="brand"><img src="icon.png" alt=""><div><strong>TAK Easy Server</strong><span>Version ${esc(state.info.version)}</span></div></div>`;
  let middle = '';
  if (state.mode === 'wizard') {
    const index = WIZARD.findIndex((w) => w.id === state.step);
    middle = `<ol class="steps" aria-label="Setup steps">${WIZARD.map((w, i) => {
      const cls = i < index ? 'done' : i === index ? 'current' : '';
      const mark = i < index ? '✓' : String(i + 1);
      return `<li class="${cls}"${i === index ? ' aria-current="step"' : ''}><span class="dot">${mark}</span>${esc(w.label)}</li>`;
    }).join('')}</ol>`;
  } else if (state.mode === 'panel') {
    middle = `<nav class="nav" aria-label="Sections">${SECTIONS.map((s) =>
      `<button data-section="${s.id}"${state.section === s.id ? ' aria-current="page"' : ''}><span aria-hidden="true">${s.glyph}</span>${esc(s.label)}</button>`).join('')}</nav>`;
  }
  $('#rail').innerHTML = `${brand}${middle}<div class="rail-foot">Built on OpenTAKServer.<br>Free and open source (GPL-3.0).</div>`;
  $('#rail').querySelectorAll('[data-section]').forEach((b) => b.addEventListener('click', () => {
    state.section = b.dataset.section; render();
  }));
}

// ---------------------------------------------------------------------------
// Wizard

function renderWizard() {
  const views = { check: wizardCheck, network: wizardNetwork, install: wizardInstall, admin: wizardAdmin, device: wizardDevice };
  $('#main').innerHTML = `<div class="page">${views[state.step]()}</div>`;
  const bind = { check: bindCheck, network: bindNetwork, install: bindInstall, admin: bindAdmin, device: bindDevice };
  bind[state.step]();
}

function go(step) { state.step = step; render(); $('#main').scrollTop = 0; }

// Step 1: check this PC
function wizardCheck() {
  const checks = state.checks;
  const list = checks ? `<ul class="checks">${checks.map((c) => {
    const cls = c.Passed ? 'ok' : c.Blocking ? 'bad' : 'note';
    const mark = c.Passed ? '✓' : c.Blocking ? '✕' : '!';
    return `<li><span class="mark ${cls}" aria-hidden="true">${mark}</span><span><strong>${esc(c.Name)}</strong> <span class="muted">${esc(c.Detail)}</span></span>${!c.Passed && c.Fix ? `<span class="fix">${esc(c.Fix)}</span>` : ''}</li>`;
  }).join('')}</ul>` : '';
  const blocked = checks && checks.some((c) => c.Blocking && !c.Passed);
  return `
    <div class="page-head"><div><h1>Set up your TAK server</h1>
      <p class="sub">This takes about 15 minutes. Your team's phones and laptops will connect to this PC over Wi-Fi or a network cable.</p></div></div>
    <div class="card">
      <h2>What setup will do</h2>
      <ul class="small muted" style="margin:0;padding-left:20px;display:flex;flex-direction:column;gap:4px">
        <li>Turn on Windows Subsystem for Linux (WSL) if it is off. This can need one restart; setup continues by itself afterwards.</li>
        <li>Download about 500 MB: Ubuntu and the OpenTAKServer software.</li>
        <li>Open network ports 80, 443, 8080, 8088, 8089, 8443 and 8446 to devices on private networks.</li>
        <li>Keep everything in one place it can remove completely later.</li>
      </ul>
    </div>
    <div class="card">
      <div class="card-head"><h2>Check this PC</h2>${checks ? '' : ''}</div>
      ${checks ? list : '<p class="muted">Setup first checks that this PC can run the server.</p>'}
      ${blocked ? '<div class="banner error"><span class="icon">✕</span><div class="body"><strong>This PC cannot run the server yet.</strong><span>Fix the items marked ✕, then check again.</span></div></div>' : ''}
    </div>
    <div class="row" style="justify-content:flex-end">
      <button class="btn" id="run-check">${checks ? 'Check again' : 'Check this PC'}</button>
      ${checks && !blocked ? '<button class="btn primary big" id="next">Continue</button>' : ''}
    </div>`;
}
function bindCheck() {
  $('#run-check').addEventListener('click', (e) => busy(e.currentTarget, 'Checking…', async () => {
    try { state.checks = await engine(['check']); } catch (error) { toast(errorText(error), 'error'); }
    render();
  }));
  const next = $('#next');
  if (next) next.addEventListener('click', async () => {
    try { state.addresses = await engine(['addresses']); } catch { state.addresses = []; }
    if (!state.choice.address && state.addresses.length) state.choice.address = state.addresses[0].Address;
    go('network');
  });
}

// Step 2: name and network
function wizardNetwork() {
  const addresses = state.addresses || [];
  const options = addresses.length ? addresses.map((a) => `
    <label class="choice"><input type="radio" name="address" value="${esc(a.Address)}" ${state.choice.address === a.Address ? 'checked' : ''}>
      <span><strong>${esc(a.Network || a.Interface)}</strong>
      <span class="muted small">${esc(a.Interface)}${a.Description ? ` · ${esc(a.Description)}` : ''} · ${esc(a.Address)}${a.Category === 'Public' ? ' · marked Public: Windows blocks devices on Public networks' : ''}</span></span></label>`).join('')
    : '<div class="banner error"><span class="icon">✕</span><div class="body"><strong>This PC is not on a network.</strong><span>Connect to Wi-Fi or plug in a network cable, then press Refresh.</span></div></div>';
  return `
    <div class="page-head"><div><h1>Name and network</h1><p class="sub">Devices see the server name. They reach the server through the network you pick.</p></div></div>
    <div class="card">
      <label class="field">Server name <span class="hint">Shown on phones in the server list. Up to 40 characters.</span>
        <input type="text" id="server-name" maxlength="40" value="${esc(state.choice.serverName)}"></label>
    </div>
    <div class="card">
      <div class="card-head"><h2>Which network will the team use?</h2><button class="btn small" id="refresh">Refresh</button></div>
      <div class="choices">${options}</div>
      <p class="small muted">Tip: give this PC a fixed address in your router so devices keep working after a restart. If the address changes, the app will warn you and help you reconnect devices.</p>
      <details><summary class="small">Advanced</summary>
        <label class="field" style="margin-top:10px">How devices reach the server
          <select id="network-mode">
            <option value="Auto" ${state.choice.networkMode === 'Auto' ? 'selected' : ''}>Automatic (recommended)</option>
            <option value="Mirrored" ${state.choice.networkMode === 'Mirrored' ? 'selected' : ''}>Mirrored networking (Windows 11 22H2 or newer)</option>
            <option value="PortProxy" ${state.choice.networkMode === 'PortProxy' ? 'selected' : ''}>Port forwarding</option>
          </select></label>
      </details>
    </div>
    <div class="row" style="justify-content:space-between">
      <button class="btn" id="back">Back</button>
      <button class="btn primary big" id="next" ${addresses.length ? '' : 'disabled'}>Install the server</button>
    </div>`;
}
function bindNetwork() {
  $('#back').addEventListener('click', () => go('check'));
  $('#refresh').addEventListener('click', (e) => busy(e.currentTarget, 'Refreshing…', async () => {
    state.choice.serverName = $('#server-name').value;
    try { state.addresses = await engine(['addresses']); } catch (error) { toast(errorText(error), 'error'); }
    render();
  }));
  $('#next').addEventListener('click', (e) => busy(e.currentTarget, 'Saving…', async () => {
    const name = $('#server-name').value.trim();
    const picked = document.querySelector('input[name="address"]:checked');
    if (!name) { toast('Give the server a name.', 'error'); return; }
    if (name.startsWith('-')) { toast('The server name cannot start with a dash.', 'error'); return; }
    state.choice.serverName = name;
    state.choice.address = picked ? picked.value : null;
    state.choice.networkMode = $('#network-mode').value;
    try {
      const args = ['settings', '-ServerName', name];
      if (state.choice.address) args.push('-Address', state.choice.address);
      await engine(args);
    } catch (error) { toast(errorText(error), 'error'); return; }
    go('install');
    runInstall();
  }));
}

// Step 3: install
function wizardInstall() {
  const i = state.install;
  const steps = i.steps.map((s, n) => {
    const active = i.running && n === i.steps.length - 1;
    return `<li class="${active ? 'active' : 'done'}">${active ? '<span class="spinner"></span>' : '<span class="tick">✓</span>'}${esc(s)}</li>`;
  }).join('');
  let panel = '';
  if (i.restart) {
    panel = `<div class="banner"><span class="icon">↻</span><div class="body"><strong>Windows needs to restart to finish turning on WSL.</strong>
      <span>After you sign in again, setup opens and continues by itself. Save your work in other apps first.</span>
      <div class="row"><button class="btn primary" id="restart-now">Restart now</button><button class="btn" id="restart-later">I will restart later</button></div></div></div>`;
  } else if (i.error) {
    panel = `<div class="banner error"><span class="icon">✕</span><div class="body"><strong>Setup stopped.</strong><pre>${esc(i.error)}</pre>
      <div class="row"><button class="btn primary" id="retry">Try again</button><button class="btn" id="diag">Save a diagnostic report</button></div>
      <span class="small muted">The report holds logs and settings, no passwords. Send it with your question when asking for help.</span></div></div>`;
  } else if (i.done) {
    panel = `<div class="banner" style="background:var(--accent-soft);border-color:transparent"><span class="icon">✓</span><div class="body"><strong>The server is installed and running.</strong><span>Next, give the administrator account a password of its own.</span></div></div>`;
  }
  return `
    <div class="page-head"><div><h1>Installing</h1><p class="sub">${i.running ? 'Keep this window open. This usually takes 10 to 20 minutes, most of it downloading.' : 'Install progress'}</p></div></div>
    <div class="card">
      ${steps ? `<ul class="progress">${steps}</ul>` : '<div class="row"><span class="spinner"></span><span>Starting…</span></div>'}
      <details id="details" ${i.error || i.showLog ? 'open' : ''}><summary class="small">Show details</summary><pre class="log" id="log">${esc(i.log.slice(-400).join('\n'))}</pre></details>
    </div>
    ${panel}
    ${i.done ? '<div class="row" style="justify-content:flex-end"><button class="btn primary big" id="next">Continue</button></div>' : ''}`;
}
function bindInstall() {
  const log = $('#log'); if (log) log.scrollTop = log.scrollHeight;
  const details = $('#details'); if (details) details.addEventListener('toggle', () => { state.install.showLog = details.open; });
  const panel = $('.banner'); if (panel && !state.install.running) panel.scrollIntoView({ block: 'nearest' });
  const on = (id, fn) => { const node = $(id); if (node) node.addEventListener('click', fn); };
  on('#retry', () => runInstall());
  on('#next', () => go('admin'));
  on('#diag', saveDiagnostics);
  on('#restart-later', async () => {
    try { await engine(['resume', 'on', '-AppPath', state.info.exe]); } catch { /* not fatal */ }
    toast('Setup will continue the next time you sign in to Windows.');
  });
  on('#restart-now', (e) => busy(e.currentTarget, 'Restarting…', async () => {
    try {
      await engine(['resume', 'on', '-AppPath', state.info.exe]);
      await engine(['restart-pc']);
      toast('Windows restarts in 10 seconds.');
    } catch (error) { toast(errorText(error), 'error'); }
  }));
}

async function runInstall() {
  const i = state.install;
  if (i.running) return;
  Object.assign(i, { running: true, steps: [], log: [], error: null, restart: false, done: false, showLog: i.showLog });
  render();
  try {
    try { await engine(['resume', 'off']); } catch { /* fine */ }
    const result = await engine(['install', '-NetworkMode', state.choice.networkMode], {
      onLine: (line) => {
        if (line.kind === 'step') i.steps.push(line.text); else i.log.push(line.text);
        if (state.step === 'install') {
          if (line.kind === 'step') render();
          else { const log = $('#log'); if (log) { log.textContent = i.log.slice(-400).join('\n'); log.scrollTop = log.scrollHeight; } }
        }
      },
    });
    if (result && result.RestartRequired) { i.restart = true; }
    else { state.status = result; i.done = true; }
  } catch (error) {
    i.error = errorText(error);
  } finally {
    i.running = false;
    if (state.step === 'install') render();
  }
}

// Step 4: administrator password
function wizardAdmin() {
  return `
    <div class="page-head"><div><h1>Protect the server</h1><p class="sub">The server starts with a well-known administrator password. Choose a new one now.</p></div></div>
    <div class="card" style="max-width:520px">
      <p>You sign in to the server's web page as <strong>administrator</strong> with this password. Keep it somewhere safe.</p>
      <label class="field">New password <span class="hint">At least 12 characters. A short sentence is easy to remember and hard to guess.</span><input type="password" id="pw1" autocomplete="new-password"></label>
      <label class="field">Type it again<input type="password" id="pw2" autocomplete="new-password"></label>
      <p class="error-text" id="pw-error" hidden></p>
      <div class="row" style="justify-content:flex-end"><button class="btn primary big" id="save-admin">Save password</button></div>
    </div>`;
}
function bindAdmin() {
  $('#pw1').focus();
  $('#save-admin').addEventListener('click', (e) => {
    const a = $('#pw1').value; const b = $('#pw2').value; const err = $('#pw-error');
    const fail = (text) => { err.textContent = text; err.hidden = false; };
    if (a.length < 12) return fail('Use at least 12 characters.');
    if (a.toLowerCase() === 'password') return fail('Choose something other than the default password.');
    if (a !== b) return fail('The two passwords are different.');
    busy(e.currentTarget, 'Saving…', async () => {
      try {
        await engine(['set-password', 'administrator'], { input: a });
        await refreshStatus();
        go('device');
      } catch (error) { fail(errorText(error)); }
    });
  });
}

// Step 5: first device
function wizardDevice() {
  const s = state.status || {};
  return `
    <div class="page-head"><div><h1>Connect your first device</h1><p class="sub">Each person gets their own username. Their phone or laptop then gets a connection file or QR code.</p></div></div>
    <div class="card">
      <dl class="facts"><dt>Server</dt><dd>${esc(s.ServerName)}</dd><dt>Address</dt><dd>${esc(s.Address || 'No network')}</dd><dt>Port</dt><dd>8089 (secure)</dd></dl>
    </div>
    <div class="row" style="justify-content:space-between">
      <button class="btn" id="skip">Skip for now</button>
      <button class="btn primary big" id="add">Connect a device</button>
    </div>`;
}
function bindDevice() {
  const finish = () => { state.mode = 'panel'; state.section = 'overview'; render(); };
  $('#skip').addEventListener('click', finish);
  $('#add').addEventListener('click', () => openAddDevice({ onClose: finish }));
}

// ---------------------------------------------------------------------------
// Control panel

function renderPanel() {
  const views = { overview: panelOverview, people: panelPeople, maintenance: panelMaintenance };
  $('#main').innerHTML = `<div class="page"><div id="panel-head"></div><div id="panel-body" class="stack" style="gap:20px">${views[state.section]()}</div></div>`;
  renderPanelHead();
  ({ overview: bindOverview, people: bindPeople, maintenance: bindMaintenance })[state.section]();
}

function renderPanelHead() {
  const head = $('#panel-head'); if (!head) return;
  const s = state.status;
  if (!s) {
    head.innerHTML = `<div class="banner error"><span class="icon">✕</span><div class="body"><strong>The app cannot reach the server engine.</strong><pre>${esc(state.statusError || '')}</pre></div></div>`;
    return;
  }
  const running = s.Running;
  const banners = [];
  if (s.AddressChanged) {
    banners.push(`<div class="banner"><span class="icon">!</span><div class="body"><strong>This PC's address changed from ${esc(s.SavedAddress)} to ${esc(s.Address || 'none')}.</strong>
      <span>Devices set up with the old address cannot connect. Update the server, then give each device a new connection file or QR code.</span>
      <div class="row"><button class="btn primary small" id="fix-address">Use the new address</button></div></div></div>`);
  }
  if (!s.AdminPasswordSet) {
    banners.push(`<div class="banner"><span class="icon">!</span><div class="body"><strong>The administrator still has the default password.</strong><div class="row"><button class="btn small" id="set-admin">Change it now</button></div></div></div>`);
  }
  head.innerHTML = `
    <div class="page-head">
      <div><h1>${esc(s.ServerName)}</h1><p class="sub">${running ? `Devices connect to <strong>${esc(s.Address || '—')}</strong>, port 8089` : 'The server is stopped. Devices cannot connect.'}</p></div>
      <div class="row"><span class="pill ${running ? 'on' : 'off'}">${running ? 'Running' : 'Stopped'}</span>
        ${running ? '<button class="btn" id="stop">Stop</button>' : '<button class="btn primary" id="start">Start</button>'}</div>
    </div>${banners.join('')}`;
  const on = (id, fn) => { const node = $(id); if (node) node.addEventListener('click', fn); };
  on('#start', (e) => busy(e.currentTarget, 'Starting…', async () => {
    try { state.status = await engine(['start']); toast('Server started.'); } catch (error) { toast(errorText(error), 'error'); }
    render();
  }));
  on('#stop', (e) => busy(e.currentTarget, 'Stopping…', async () => {
    try { await engine(['stop']); await refreshStatus(); toast('Server stopped.'); } catch (error) { toast(errorText(error), 'error'); }
    render();
  }));
  on('#fix-address', (e) => busy(e.currentTarget, 'Updating…', async () => {
    try { state.status = await engine(['repair-address']); toast('Updated. Now reconnect each device.'); } catch (error) { toast(errorText(error), 'error'); }
    render();
  }));
  on('#set-admin', () => openPasswordDialog('administrator'));
}

function panelOverview() {
  const s = state.status || {};
  const web = s.Address ? `https://${s.Address}` : null;
  return `
    <div class="grid-2">
      <div class="card">
        <h2>Connect devices</h2>
        <p class="muted">Phones and laptops on the same network connect to:</p>
        <div class="big-address">${esc(s.Address || 'No network')}</div>
        <p class="small muted">Port 8089, secure. Each device signs in with its own username and password.</p>
        <div class="row"><button class="btn primary" id="add-device" ${s.Running ? '' : 'disabled'}>Connect a device</button></div>
      </div>
      <div class="card">
        <h2>Web map and admin page</h2>
        <p class="muted">See everyone on a map, chat, and manage the server in your browser. Sign in as administrator.</p>
        <p class="small muted">The browser warns that the connection is not private, because the server made its own certificate. Choose to continue.</p>
        <div class="row"><button class="btn" id="open-web" ${web && s.Running ? '' : 'disabled'}>Open the web map</button></div>
      </div>
    </div>
    <div class="card">
      <div class="card-head"><h2>Server</h2></div>
      <dl class="facts">
        <dt>Status</dt><dd>${s.Running ? 'Running' : 'Stopped'}</dd>
        <dt>Address</dt><dd>${esc(s.Address || '—')}</dd>
        <dt>Network mode</dt><dd>${esc(s.NetworkMode || '—')}</dd>
        <dt>Software</dt><dd class="mono">${esc(s.Versions || '—')}</dd>
        <dt>Certificate</dt><dd><span class="mono small" id="ca-fp">${esc(state.caFingerprint || (s.Running ? 'Loading…' : '—'))}</span>
          <div class="small muted" style="font-weight:400">The server's own certificate authority (SHA-256). If a browser or device shows a fingerprint, it should match.</div></dd>
      </dl>
      <label class="switch"><span><strong>Start with Windows</strong><br><span class="small muted">Starts the server when you sign in, without opening this app.</span></span>
        <input type="checkbox" id="autostart" ${s.Autostart ? 'checked' : ''}></label>
    </div>`;
}
function bindOverview() {
  const s = state.status || {};
  if (s.Running && !state.caFingerprint) {
    engine(['ca-info']).then((r) => { state.caFingerprint = r.Fingerprint; const node = $('#ca-fp'); if (node) node.textContent = r.Fingerprint; })
      .catch(() => { const node = $('#ca-fp'); if (node) node.textContent = 'Not available'; });
  }
  $('#add-device').addEventListener('click', () => openAddDevice({}));
  $('#open-web').addEventListener('click', () => backend.openUrl(`https://${s.Address}`));
  $('#autostart').addEventListener('change', async (e) => {
    const on = e.currentTarget.checked;
    try { await engine(['autostart', on ? 'on' : 'off']); await refreshStatus(); toast(on ? 'The server will start with Windows.' : 'The server will not start with Windows.'); }
    catch (error) { e.currentTarget.checked = !on; toast(errorText(error), 'error'); }
  });
}

function panelPeople() {
  const users = state.users;
  const devices = state.devices;
  const userRows = users ? (users.length ? users.map((u) => `
      <tr><td><strong>${esc(u.username)}</strong> ${u.admin ? '<span class="tag">Administrator</span>' : ''}</td>
      <td class="muted">${u.devices ? `${u.devices} device${u.devices === 1 ? '' : 's'}` : 'No devices yet'}</td>
      <td class="actions">
        <button class="btn small" data-act="device" data-user="${esc(u.username)}" ${state.status && state.status.Running ? '' : 'disabled'}>Connect a device</button>
        <button class="btn small" data-act="password" data-user="${esc(u.username)}">Change password</button>
        ${u.username === 'administrator' ? '' : `<button class="btn small danger" data-act="remove" data-user="${esc(u.username)}">Remove</button>`}
      </td></tr>`).join('') : '<tr><td colspan="3" class="empty">No users yet.</td></tr>')
    : '<tr><td colspan="3"><div class="row muted"><span class="spinner"></span>Loading…</div></td></tr>';
  const deviceRows = devices ? (devices.length ? devices.map((d) => `
      <tr><td><strong>${esc(d.callsign || d.uid)}</strong></td><td>${esc(d.user || '—')}</td>
      <td class="muted">${esc([d.platform, d.version].filter(Boolean).join(' ') || '—')}</td>
      <td class="muted">${d.lastSeen ? esc(new Date(d.lastSeen).toLocaleString()) : '—'}</td></tr>`).join('')
      : '<tr><td colspan="4" class="empty">No device has connected yet.</td></tr>')
    : '<tr><td colspan="4"><div class="row muted"><span class="spinner"></span>Loading…</div></td></tr>';
  return `
    <div class="card">
      <div class="card-head"><h2>People</h2><button class="btn primary" id="add-user">Add a person</button></div>
      <p class="small muted">Give each person their own username. Removing a person stops their devices from signing in again.</p>
      <table class="list"><thead><tr><th>Username</th><th>Devices</th><th></th></tr></thead><tbody>${userRows}</tbody></table>
    </div>
    <div class="card">
      <div class="card-head"><h2>Devices that have connected</h2><button class="btn small" id="reload">Refresh</button></div>
      <table class="list"><thead><tr><th>Callsign</th><th>Person</th><th>App</th><th>Last seen</th></tr></thead><tbody>${deviceRows}</tbody></table>
    </div>`;
}
async function loadPeople() {
  if (!(state.status && state.status.Running)) { state.users = []; state.devices = []; return; }
  try { [state.users, state.devices] = await Promise.all([engine(['users']), engine(['devices'])]); }
  catch (error) { state.users = state.users || []; state.devices = state.devices || []; toast(errorText(error), 'error'); }
}
function bindPeople() {
  if (state.users === null) { loadPeople().then(() => { if (state.section === 'people') renderPanel(); }); }
  $('#reload').addEventListener('click', (e) => busy(e.currentTarget, 'Refreshing…', async () => { await loadPeople(); renderPanel(); }));
  $('#add-user').addEventListener('click', () => openAddUser());
  document.querySelectorAll('[data-act]').forEach((b) => b.addEventListener('click', () => {
    const user = b.dataset.user;
    if (b.dataset.act === 'device') openAddDevice({ user });
    if (b.dataset.act === 'password') openPasswordDialog(user, (state.users || []).some((u) => u.username === user && u.admin));
    if (b.dataset.act === 'remove') confirmDialog({
      title: `Remove ${user}?`, body: `${user} and their devices will no longer be able to sign in. Their past positions and messages stay on the server.`,
      action: 'Remove', danger: true,
      run: async () => { state.users = await engine(['remove-user', user]); toast(`${user} was removed.`); renderPanel(); },
    });
  }));
}

function panelMaintenance() {
  return `
    <div class="grid-2">
      <div class="card"><h2>Back up</h2><p class="muted">Saves people, devices, map data and certificates to one encrypted file. Keep a copy off this PC, and keep the passphrase somewhere else.</p>
        <div class="row"><button class="btn primary" id="backup">Save a backup</button><button class="btn" id="restore">Restore from a backup</button></div></div>
      <div class="card"><h2>Get help</h2><p class="muted">A diagnostic report holds setup logs and settings, no passwords. Send it with your question.</p>
        <div class="row"><button class="btn" id="diag">Save a diagnostic report</button><button class="btn" id="show-log">Show the server log</button></div></div>
      <div class="card"><h2>Updates</h2><p class="muted">You are using version ${esc(state.info.version)}. Updates never install by themselves.</p>
        <div class="row"><button class="btn" id="update">Check for updates</button></div><div id="update-result"></div></div>
      <div class="card"><h2>Network</h2><p class="muted">If devices on the same Wi-Fi cannot reach the server, repair the firewall rules and network path.</p>
        <div class="row"><button class="btn" id="repair">Repair the network</button></div></div>
    </div>
    <div class="card danger-zone"><h2>Remove the server</h2>
      <p class="muted">Deletes the server and everything on it: people, devices, maps and certificates. Save a backup first if you may need them. WSL itself stays installed.</p>
      <div class="row"><button class="btn danger" id="uninstall">Remove the server</button></div></div>`;
}
function bindMaintenance() {
  $('#backup').addEventListener('click', () => openBackupDialog());
  $('#restore').addEventListener('click', async () => {
    const path = await backend.open({ title: 'Choose a backup', multiple: false, filters: [{ name: 'TAK Easy Server backup', extensions: ['tesbackup'] }] });
    if (!path) return;
    openRestoreDialog(path);
  });
  $('#diag').addEventListener('click', saveDiagnostics);
  $('#show-log').addEventListener('click', (e) => busy(e.currentTarget, 'Loading…', async () => {
    try {
      const r = await engine(['logs', '-Lines', '300']);
      modal(`<div class="modal-head"><h2>Server log</h2><button class="close" data-close aria-label="Close">×</button></div><pre class="log" style="max-height:60vh">${esc((r.Lines || []).join('\n'))}</pre>`);
    } catch (error) { toast(errorText(error), 'error'); }
  }));
  $('#update').addEventListener('click', (e) => busy(e.currentTarget, 'Checking…', async () => {
    const box = $('#update-result');
    try {
      const r = await engine(['update-check', '-Version', state.info.version]);
      box.innerHTML = r.UpdateAvailable
        ? `<p><strong>Version ${esc(r.Latest)} is available.</strong> <button class="btn link" id="get-update">Download it</button></p>`
        : '<p class="muted">You have the latest version.</p>';
      const get = $('#get-update'); if (get) get.addEventListener('click', () => backend.openUrl(r.Url));
    } catch (error) { box.innerHTML = `<p class="error-text">Could not check: ${esc(errorText(error))}</p>`; }
  }));
  $('#repair').addEventListener('click', (e) => busy(e.currentTarget, 'Repairing…', async () => {
    try { await engine(['network']); await refreshStatus(); toast('Network path repaired.'); renderPanelHead(); } catch (error) { toast(errorText(error), 'error'); }
  }));
  $('#uninstall').addEventListener('click', () => confirmDialog({
    title: 'Remove the server and all its data?', body: 'This cannot be undone. Type REMOVE to confirm.', action: 'Remove everything', danger: true, typed: 'REMOVE',
    run: async () => { await engine(['uninstall']); state.status = null; state.checks = null; state.install = { running: false, steps: [], log: [], error: null, restart: false, done: false }; state.mode = 'wizard'; state.step = 'check'; toast('The server was removed.'); render(); },
  }));
}

function saveDiagnostics() {
  const m = modal(`
    <div class="modal-head"><h2>Save a diagnostic report</h2><button class="close" data-close aria-label="Close">×</button></div>
    <p>The report holds setup logs, settings and check results. It never holds passwords.</p>
    <label class="row small" style="align-items:flex-start;flex-wrap:nowrap"><input type="checkbox" id="dg-log" style="margin-top:4px">
      <span>Include the server log. It helps with connection problems, but names people, callsigns and device addresses.</span></label>
    <div class="modal-foot"><button class="btn" data-close>Cancel</button><button class="btn primary" id="dg-save">Choose where to save</button></div>`, { narrow: true });
  $('#dg-save', m.root).addEventListener('click', async () => {
    const withLog = $('#dg-log', m.root).checked;
    const path = await backend.save({ title: 'Save a diagnostic report', defaultPath: `TAK-Easy-Server-diagnostics-${today()}.zip`, filters: [{ name: 'Zip file', extensions: ['zip'] }] });
    if (!path) return;
    m.close();
    try { await engine(withLog ? ['diagnostics', path, '-IncludeServerLog'] : ['diagnostics', path]); toast('Diagnostic report saved.'); }
    catch (error) { toast(errorText(error), 'error'); }
  });
}

function openBackupDialog() {
  const m = modal(`
    <div class="modal-head"><h2>Save an encrypted backup</h2><button class="close" data-close aria-label="Close">×</button></div>
    <p>The backup holds the server's certificate key, everyone's password hashes and all map history, so it is locked with a passphrase.</p>
    <label class="field">Passphrase <span class="hint">At least 10 characters. Without it the backup cannot be restored, and nobody can recover it.</span><input type="password" id="bk1" autocomplete="new-password"></label>
    <label class="field">Type it again<input type="password" id="bk2" autocomplete="new-password"></label>
    <p class="error-text" id="bk-error" hidden></p>
    <div class="modal-foot"><button class="btn" data-close>Cancel</button><button class="btn primary" id="bk-save">Choose where to save</button></div>`, { narrow: true });
  $('#bk-save', m.root).addEventListener('click', async (e) => {
    const button = e.currentTarget;
    const a = $('#bk1', m.root).value; const b = $('#bk2', m.root).value; const err = $('#bk-error', m.root);
    const fail = (t) => { err.textContent = t; err.hidden = false; };
    if (a.length < 10) return fail('Use at least 10 characters.');
    if (a !== b) return fail('The two passphrases are different.');
    const path = await backend.save({ title: 'Save a backup', defaultPath: `TAK-Easy-Server-backup-${today()}.tesbackup`, filters: [{ name: 'TAK Easy Server backup', extensions: ['tesbackup'] }] });
    if (!path) return;
    busy(button, 'Saving…', async () => {
      try { const r = await engine(['backup', path], { input: a }); m.close(); toast(`Backup saved (${Math.round(r.Bytes / 1048576 * 10) / 10} MB).`); }
      catch (error) { fail(errorText(error)); }
    });
  });
}

function openRestoreDialog(path) {
  const m = modal(`
    <div class="modal-head"><h2>Restore this backup?</h2><button class="close" data-close aria-label="Close">×</button></div>
    <p class="mono small urlbox">${esc(path)}</p>
    <p>Everything on the server now is replaced by the backup: people, devices, map data and certificates. Devices connected since the backup may need to connect again.</p>
    <label class="field">Backup passphrase<input type="password" id="rs-pass" autocomplete="off"></label>
    <p class="error-text" id="rs-error" hidden></p>
    <div class="modal-foot"><button class="btn" data-close>Cancel</button><button class="btn danger solid" id="rs-go">Restore</button></div>`, { narrow: true });
  $('#rs-go', m.root).addEventListener('click', (e) => {
    const pass = $('#rs-pass', m.root).value; const err = $('#rs-error', m.root);
    if (!pass) { err.textContent = 'Type the passphrase used when the backup was saved.'; err.hidden = false; return; }
    busy(e.currentTarget, 'Restoring…', async () => {
      try {
        state.status = await engine(['restore', path], { input: pass });
        state.users = null; state.devices = null; state.caFingerprint = null;
        m.close(); toast('Backup restored.'); render();
      } catch (error) { err.textContent = errorText(error); err.hidden = false; }
    });
  });
}

// ---------------------------------------------------------------------------
// Dialogs

function modal(html, { narrow = false, onClose } = {}) {
  const root = $('#modal-root');
  root.innerHTML = `<div class="modal-backdrop"><div class="modal ${narrow ? 'narrow' : ''}" role="dialog" aria-modal="true">${html}</div></div>`;
  const close = () => { root.innerHTML = ''; document.removeEventListener('keydown', onKey); if (onClose) onClose(); };
  const onKey = (e) => { if (e.key === 'Escape') close(); };
  document.addEventListener('keydown', onKey);
  root.querySelectorAll('[data-close]').forEach((b) => b.addEventListener('click', close));
  const first = root.querySelector('input, select, .modal button:not(.close)');
  if (first) first.focus();
  return { root: root.querySelector('.modal'), close };
}

function confirmDialog({ title, body, action, danger, typed, run }) {
  const m = modal(`
    <div class="modal-head"><h2>${esc(title)}</h2><button class="close" data-close aria-label="Close">×</button></div>
    <p>${esc(body)}</p>
    ${typed ? `<input type="text" id="typed" autocomplete="off" aria-label="Type ${esc(typed)} to confirm">` : ''}
    <p class="error-text" id="confirm-error" hidden></p>
    <div class="modal-foot"><button class="btn" data-close>Cancel</button><button class="btn ${danger ? 'danger solid' : 'primary'}" id="confirm">${esc(action)}</button></div>`, { narrow: true });
  $('#confirm', m.root).addEventListener('click', (e) => {
    if (typed && $('#typed', m.root).value.trim() !== typed) { const err = $('#confirm-error', m.root); err.textContent = `Type ${typed} to confirm.`; err.hidden = false; return; }
    busy(e.currentTarget, 'Working…', async () => {
      try { await run(); m.close(); } catch (error) { const err = $('#confirm-error', m.root); err.textContent = errorText(error); err.hidden = false; }
    });
  });
}

function openPasswordDialog(user, isAdmin = user === 'administrator') {
  const minimum = isAdmin ? 12 : 8;
  const m = modal(`
    <div class="modal-head"><h2>New password for ${esc(user)}</h2><button class="close" data-close aria-label="Close">×</button></div>
    <label class="field">New password <span class="hint">At least ${minimum} characters.</span><input type="password" id="np1" autocomplete="new-password"></label>
    <label class="field">Type it again<input type="password" id="np2" autocomplete="new-password"></label>
    ${user === 'administrator' ? '' : '<p class="small muted">Devices that saved the old password ask for the new one the next time they connect.</p>'}
    <p class="error-text" id="np-error" hidden></p>
    <div class="modal-foot"><button class="btn" data-close>Cancel</button><button class="btn primary" id="np-save">Save</button></div>`, { narrow: true });
  $('#np-save', m.root).addEventListener('click', (e) => {
    const a = $('#np1', m.root).value; const b = $('#np2', m.root).value; const err = $('#np-error', m.root);
    const fail = (t) => { err.textContent = t; err.hidden = false; };
    if (a.length < minimum) return fail(`Use at least ${minimum} characters.`);
    if (a !== b) return fail('The two passwords are different.');
    busy(e.currentTarget, 'Saving…', async () => {
      try { await engine(['set-password', user], { input: a }); await refreshStatus(); m.close(); toast(`Password changed for ${user}.`); renderPanelHead(); }
      catch (error) { fail(errorText(error)); }
    });
  });
}

function userFormHtml(prefix) {
  return `
    <label class="field">Username <span class="hint">Letters, numbers, dots, dashes. For example a callsign or first name.</span><input type="text" id="${prefix}-name" autocomplete="off" spellcheck="false"></label>
    <label class="field">Password <span class="hint">At least 8 characters. The person types it once on their device.</span><input type="password" id="${prefix}-pw" autocomplete="new-password"></label>`;
}
function readUserForm(root, prefix) {
  const name = $(`#${prefix}-name`, root).value.trim();
  const password = $(`#${prefix}-pw`, root).value;
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(name)) throw new Error('Usernames use letters, numbers, dots, dashes or underscores, and start with a letter or number.');
  if (password.length < 8) throw new Error('Passwords need at least 8 characters.');
  return { name, password };
}

function openAddUser() {
  const m = modal(`
    <div class="modal-head"><h2>Add a person</h2><button class="close" data-close aria-label="Close">×</button></div>
    ${userFormHtml('nu')}
    <label class="row small"><input type="checkbox" id="nu-admin"> Can manage the server (administrator)</label>
    <p class="error-text" id="nu-error" hidden></p>
    <div class="modal-foot"><button class="btn" data-close>Cancel</button><button class="btn primary" id="nu-save">Add</button></div>`, { narrow: true });
  $('#nu-save', m.root).addEventListener('click', (e) => {
    const err = $('#nu-error', m.root);
    let form; try { form = readUserForm(m.root, 'nu'); } catch (error) { err.textContent = error.message; err.hidden = false; return; }
    const admin = $('#nu-admin', m.root).checked;
    if (admin && form.password.length < 12) { err.textContent = 'Administrator passwords need at least 12 characters.'; err.hidden = false; return; }
    const args = ['add-user', form.name]; if (admin) args.push('-Admin');
    busy(e.currentTarget, 'Adding…', async () => {
      try { state.users = await engine(args, { input: form.password }); m.close(); toast(`${form.name} was added.`); renderPanel(); }
      catch (error) { err.textContent = errorText(error); err.hidden = false; }
    });
  });
}

// Add a device: 1 choose the app, 2 choose the person, 3 show the QR code or file.
const DEVICE_TYPES = {
  atak: { glyph: '▣', name: 'Android phone', title: 'an Android phone', app: 'ATAK', blurb: 'ATAK-CIV from the Play Store' },
  itak: { glyph: '◧', name: 'iPhone or iPad', title: 'an iPhone or iPad', app: 'iTAK', blurb: 'iTAK from the App Store' },
  wintak: { glyph: '▤', name: 'Windows laptop', title: 'a Windows laptop', app: 'WinTAK', blurb: 'WinTAK-CIV for Windows' },
};

function openAddDevice({ user, onClose } = {}) {
  const flow = { type: null, user: user || null, users: null, result: null };
  const m = modal('<div class="loading" style="min-height:200px"><div class="spinner"></div></div>', { onClose });

  const head = (title, sub) => `<div class="modal-head"><div><h2>${esc(title)}</h2>${sub ? `<p class="muted">${esc(sub)}</p>` : ''}</div><button class="close" data-close aria-label="Close">×</button></div>`;
  const wireClose = () => m.root.querySelectorAll('[data-close]').forEach((b) => b.addEventListener('click', m.close));

  function stepType() {
    m.root.innerHTML = `${head('Connect a device', 'Which app will it use?')}
      <div class="tiles">${Object.entries(DEVICE_TYPES).map(([id, t]) => `<button class="tile" data-type="${id}"><span class="glyph" aria-hidden="true">${t.glyph}</span><strong>${esc(t.name)}</strong><span>${esc(t.blurb)}</span></button>`).join('')}</div>
      <p class="small muted">Install the app on the device first. The device must be on the same network as this PC.</p>`;
    wireClose();
    m.root.querySelectorAll('[data-type]').forEach((b) => b.addEventListener('click', () => { flow.type = b.dataset.type; flow.user ? make() : stepUser(); }));
    m.root.querySelector('.tile').focus();
  }

  async function stepUser() {
    if (!flow.users) {
      try { flow.users = await engine(['users']); } catch (error) { flow.users = []; toast(errorText(error), 'error'); }
    }
    const existing = flow.users.filter((u) => u.username !== 'administrator');
    m.root.innerHTML = `${head(`Who will use ${DEVICE_TYPES[flow.type].title}?`, 'The device signs in as this person.')}
      <div class="choices">
        ${existing.map((u, i) => `<label class="choice"><input type="radio" name="who" value="${esc(u.username)}" ${i === 0 ? 'checked' : ''}><span><strong>${esc(u.username)}</strong><span class="muted small">${u.devices ? `${u.devices} device${u.devices === 1 ? '' : 's'} so far` : 'No devices yet'}</span></span></label>`).join('')}
        <label class="choice"><input type="radio" name="who" value="" ${existing.length ? '' : 'checked'}><span><strong>Someone new</strong><span class="muted small">Create a username and password</span></span></label>
      </div>
      <div id="new-person" class="stack" ${existing.length ? 'hidden' : ''}>${userFormHtml('dp')}</div>
      <p class="error-text" id="dp-error" hidden></p>
      <div class="modal-foot"><button class="btn" id="dp-back">Back</button><button class="btn primary" id="dp-next">Continue</button></div>`;
    wireClose();
    const toggle = () => { $('#new-person', m.root).hidden = !!(m.root.querySelector('input[name="who"]:checked') || {}).value; };
    m.root.querySelectorAll('input[name="who"]').forEach((r) => r.addEventListener('change', toggle));
    $('#dp-back', m.root).addEventListener('click', stepType);
    $('#dp-next', m.root).addEventListener('click', (e) => {
      const err = $('#dp-error', m.root);
      const picked = m.root.querySelector('input[name="who"]:checked').value;
      if (picked) { flow.user = picked; make(); return; }
      let form; try { form = readUserForm(m.root, 'dp'); } catch (error) { err.textContent = error.message; err.hidden = false; return; }
      busy(e.currentTarget, 'Adding…', async () => {
        try { state.users = await engine(['add-user', form.name], { input: form.password }); flow.user = form.name; flow.newPassword = true; make(); }
        catch (error) { err.textContent = errorText(error); err.hidden = false; }
      });
    });
  }

  async function make(saveTo) {
    m.root.innerHTML = `${head('Preparing the connection…')}<div class="row"><span class="spinner"></span><span class="muted">Making a connection file for ${esc(flow.user)}…</span></div>`;
    wireClose();
    const args = ['package', flow.user];
    if (saveTo) args.push('-SaveTo', saveTo);
    try { flow.result = await engine(args); showResult(); }
    catch (error) {
      m.root.innerHTML = `${head('Could not make the connection')}<div class="banner error"><span class="icon">✕</span><div class="body"><pre>${esc(errorText(error))}</pre></div></div><div class="modal-foot"><button class="btn" data-close>Close</button></div>`;
      wireClose();
    }
  }

  async function chooseFolderAndSave() {
    const folder = await backend.open({ title: 'Choose where to save the connection file', directory: true });
    if (folder) make(folder);
  }

  function showResult() {
    const r = flow.result; const t = DEVICE_TYPES[flow.type];
    const signIn = `When asked, sign in as <strong>${esc(r.Username)}</strong> with ${flow.newPassword ? 'the password you just chose' : 'their password'}.`;
    let body = '';
    if (flow.type === 'atak') {
      body = `<div class="connect"><div class="qr">${qrSvg(r.AtakUrl)}</div><div class="stack">
        <ol class="howto">
          <li>On the Android phone, open the camera and point it at this code.</li>
          <li>Tap the link. The phone downloads a small file.</li>
          <li>Open the file with <strong>ATAK</strong>. If the phone asks which app, choose ATAK.</li>
          <li>${signIn}</li>
          <li>The server appears in ATAK with a green dot when connected.</li>
        </ol>
        <p class="small muted">This code works for ${esc(r.ExpiresMinutes || 15)} minutes. No camera? On the phone's browser, go to:</p><div class="urlbox mono small">${esc(r.AtakUrl)}</div>
        <div class="row"><button class="btn small" id="save-file">Save the file instead</button></div></div></div>`;
    } else if (flow.type === 'itak') {
      body = `<div class="connect"><div class="qr">${qrSvg(r.ItakQr)}</div><div class="stack">
        <ol class="howto">
          <li>Open <strong>iTAK</strong> on the iPhone or iPad.</li>
          <li>Go to <strong>Settings</strong>, then <strong>Network</strong>, then <strong>Servers</strong>, and tap <strong>+</strong>.</li>
          <li>Choose <strong>Scan QR</strong> and point the camera at this code.</li>
          <li>${signIn}</li>
        </ol>
        <p class="small muted">This code holds only the server name and address, no password.</p></div></div>`;
    } else {
      body = r.SavedPath
        ? `<div class="stack"><div class="banner" style="background:var(--accent-soft);border-color:transparent"><span class="icon">✓</span><div class="body"><strong>Saved the connection file.</strong><span class="mono small">${esc(r.SavedPath)}</span>
            <div class="row"><button class="btn small" id="reveal">Show in folder</button></div></div></div>
          <ol class="howto">
            <li>Copy the file to the Windows laptop, for example with a USB stick.</li>
            <li>In <strong>WinTAK</strong>, open the <strong>Import</strong> tool and choose the file.</li>
            <li>${signIn}</li>
          </ol></div>`
        : `<p>WinTAK uses a connection file. Choose where to save it.</p><div class="row"><button class="btn primary" id="save-file">Save the connection file</button></div>`;
    }
    const fingerprint = r.CaFingerprint ? `<details class="small"><summary>Check the server's certificate</summary>
        <p class="muted" style="margin-top:6px">If the device shows a certificate fingerprint while connecting, it should be:</p>
        <p class="mono urlbox">${esc(r.CaFingerprint)}</p></details>` : '';
    m.root.innerHTML = `${head(`Connect ${t.title} for ${r.Username}`, `${t.app} · server ${r.ServerName} at ${r.Address}`)}${body}${fingerprint}
      <div class="modal-foot"><button class="btn" id="another">Connect another device</button><button class="btn primary" data-close>Done</button></div>`;
    wireClose();
    const save = $('#save-file', m.root); if (save) save.addEventListener('click', chooseFolderAndSave);
    const reveal = $('#reveal', m.root); if (reveal) reveal.addEventListener('click', () => backend.reveal(r.SavedPath).catch(() => {}));
    $('#another', m.root).addEventListener('click', () => { flow.type = null; flow.user = user || null; flow.result = null; flow.newPassword = false; flow.users = null; stepType(); });
    if (state.users) state.users = null;
  }

  stepType();
}

boot();
