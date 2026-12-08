// Preview stand-in for the native side, used only when the page runs in a
// plain browser (no window.__TAURI__). It fakes the engine so the screens can
// be reviewed and screenshotted. Choose a starting point with ?scenario=
//   fresh (default)  nothing installed yet
//   panel            installed and running
//   changed          installed, the PC's address changed
//   restart          install that needs a Windows restart
//   error            install that fails
// Add &clean to hide the preview label (for documentation screenshots).
'use strict';

(function () {
  if (window.__TAURI__) return;
  const scenario = new URLSearchParams(location.search).get('scenario') || 'fresh';
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  let listener = null;
  const emit = (job, kind, text) => listener && listener({ payload: { job, kind, text } });

  const installedStatus = () => ({
    Installed: true, Running: true, PendingInstall: false, NetworkMode: 'Mirrored', ServerName: 'Rescue Team North',
    Address: scenario === 'changed' ? '192.168.1.57' : '192.168.1.42', SavedAddress: '192.168.1.42',
    AddressChanged: scenario === 'changed', Addresses: ['192.168.1.42'], AdminPasswordSet: true, Autostart: true,
    Services: {}, Versions: 'opentakserver=1.8.4; ui=v1.8.2; mediamtx=1.13.0', Distro: 'TakEasyServer',
  });
  let status = scenario === 'fresh' || scenario === 'restart' || scenario === 'error'
    ? { Installed: false, Running: false, PendingInstall: false, ServerName: 'TAK Easy Server', Address: '192.168.1.42', AddressChanged: false, AdminPasswordSet: false, Addresses: ['192.168.1.42'] }
    : installedStatus();

  let users = [
    { username: 'administrator', admin: true, active: true, devices: 0 },
    { username: 'alpha-1', admin: false, active: true, devices: 1 },
    { username: 'medic.jones', admin: false, active: true, devices: 2 },
  ];
  const devices = [
    { callsign: 'ALPHA-1', user: 'alpha-1', platform: 'ATAK-CIV', version: '5.4.0', lastSeen: new Date(Date.now() - 120000).toISOString() },
    { callsign: 'MEDIC', user: 'medic.jones', platform: 'iTAK', version: '2.12', lastSeen: new Date(Date.now() - 3600000).toISOString() },
    { callsign: 'MEDIC-LAPTOP', user: 'medic.jones', platform: 'WinTAK-CIV', version: '5.3', lastSeen: new Date(Date.now() - 86400000).toISOString() },
  ];

  const FINGERPRINT = '3F:A1:9C:0E:7B:22:D4:5A:91:6C:E0:38:B7:4F:12:AD:65:C9:0B:7E:F3:48:2D:A6:5E:71:C4:09:BB:3A:86:D2';
  async function engine({ job, args, input }) {
    const [command, value] = args;
    await wait(350);
    switch (command) {
      case 'status': return status;
      case 'check': return [
        { Name: 'Windows version', Passed: true, Detail: 'Build 26100', Fix: '', Blocking: true },
        { Name: '64-bit Intel or AMD processor', Passed: true, Detail: 'AMD64', Fix: '', Blocking: true },
        { Name: 'Virtualization', Passed: true, Detail: 'Available', Fix: '', Blocking: true },
        { Name: 'Memory', Passed: true, Detail: '16 GB', Fix: '', Blocking: true },
        { Name: 'Free disk space', Passed: true, Detail: '212.4 GB free on C:', Fix: '', Blocking: true },
        { Name: 'WSL', Passed: scenario !== 'restart', Detail: scenario === 'restart' ? 'Not installed' : 'Installed', Fix: 'Setup will install it. This needs one restart.', Blocking: false },
        { Name: 'Administrator rights', Passed: true, Detail: 'Yes', Fix: '', Blocking: false },
      ];
      case 'addresses': return [
        { Address: '192.168.1.42', Interface: 'Wi-Fi', Description: 'Intel Wi-Fi 6E AX211', Network: 'FieldOps-5G', Category: 'Private', Manual: false },
        { Address: '10.20.0.15', Interface: 'Ethernet', Description: 'Realtek USB GbE', Network: 'Network 2', Category: 'Public', Manual: true },
      ];
      case 'settings': return status;
      case 'install': {
        const steps = ['Checking this PC', 'Updating WSL', 'Downloading Ubuntu (about 350 MB)', 'Creating the server environment', 'Preparing the server environment', 'Installing system packages', 'Installing OpenTAKServer 1.8.4', 'Setting up the database', 'Creating the certificate authority', 'Setting up nginx', 'Opening the network path', 'Starting the server'];
        const stopAt = scenario === 'restart' ? 1 : scenario === 'error' ? 6 : steps.length;
        for (let i = 0; i < stopAt; i++) {
          emit(job, 'step', steps[i]);
          for (let j = 0; j < 3; j++) { emit(job, 'log', `${steps[i].toLowerCase()} ... ${j + 1}/3`); await wait(120); }
          await wait(250);
        }
        if (scenario === 'restart') return { RestartRequired: true, Message: 'Restart Windows, then run setup again to continue.' };
        if (scenario === 'error') throw "Step 'provision.sh' failed (exit code 100). See the log: C:\\Users\\Lei\\AppData\\Local\\TakEasyServer\\logs\\install-20261208-101500.log";
        status = { ...installedStatus(), AdminPasswordSet: false };
        return status;
      }
      case 'set-password':
        if (value === 'administrator' && (!input || input.length < 12)) throw 'The administrator password needs at least 12 characters.';
        if (!input || input.length < 8) throw 'Passwords need at least 8 characters.';
        if (value === 'administrator') status = { ...status, AdminPasswordSet: true };
        return { Username: value, Changed: true };
      case 'start': status = { ...status, Running: true }; return status;
      case 'stop': status = { ...status, Running: false }; return { Stopped: true };
      case 'users': return users;
      case 'devices': return devices;
      case 'add-user':
        if (users.some((u) => u.username === value)) throw `A user called ${value} already exists.`;
        users = [...users, { username: value, admin: args.includes('-Admin'), active: true, devices: 0 }];
        return users;
      case 'remove-user': users = users.filter((u) => u.username !== value); return users;
      case 'package': {
        const saveTo = args[args.indexOf('-SaveTo') + 1];
        const file = `Rescue-Team-North-${value}.zip`;
        return {
          Username: value, Address: status.Address, ServerName: status.ServerName,
          AtakUrl: `http://${status.Address}:8080/tes/Xr4pQ8nVd2LkT0aMw9ZbYc1e/${file}`,
          ItakQr: `${status.ServerName},${status.Address},8089,SSL`, FileName: file,
          CaFingerprint: FINGERPRINT, ExpiresMinutes: 15,
          SavedPath: args.includes('-SaveTo') ? `${saveTo}\\${file}` : null,
        };
      }
      case 'repair-address': status = { ...status, AddressChanged: false, SavedAddress: status.Address }; return status;
      case 'logs': return { Lines: ['[2026-12-08 10:15:02] OpenTAKServer 1.8.4', '[2026-12-08 10:15:03] Starting in production mode', '[2026-12-08 10:21:44] ALPHA-1 connected from 192.168.1.61'] };
      case 'update-check': return { Current: '0.4.0', Latest: 'v0.4.0', UpdateAvailable: false, Url: 'https://github.com/Dadaranger/TAK-Easy-Server/releases' };
      case 'backup':
        if (!input || input.length < 10) throw 'The backup passphrase needs at least 10 characters.';
        return { Path: value, Bytes: 48234567 };
      case 'restore':
        if (input !== 'correct-horse-battery') throw 'Wrong passphrase, or this is not a TAK Easy Server backup.';
        return status;
      case 'diagnostics': return { Path: value };
      case 'ca-info': return { Fingerprint: FINGERPRINT };
      case 'autostart': status = { ...status, Autostart: value === 'on' }; return { Autostart: value === 'on' };
      case 'uninstall': status = { Installed: false, Running: false, PendingInstall: false, ServerName: 'TAK Easy Server', AdminPasswordSet: false, Addresses: [] }; return { Removed: true };
      default: return {};
    }
  }

  window.TesMock = {
    real: false,
    invoke: async (command, args) => {
      if (command === 'app_info') return { version: '0.4.0', exe: 'C:\\Program Files\\TAK Easy Server\\tak-easy-server.exe', resumed: false };
      try { return await engine(args); } catch (error) { throw String(error); }
    },
    listen: (_event, handler) => { listener = handler; return Promise.resolve(() => {}); },
    openUrl: async (url) => { window.open(url, '_blank'); },
    reveal: async () => {},
    save: async (options) => `C:\\Users\\Lei\\Documents\\${options.defaultPath}`,
    open: async (options) => (options.directory ? 'C:\\Users\\Lei\\Desktop' : 'C:\\Users\\Lei\\Documents\\TAK-Easy-Server-backup-20261201.tesbackup'),
  };
  document.addEventListener('DOMContentLoaded', () => {
    if (new URLSearchParams(location.search).has('clean')) return;
    const note = document.createElement('div');
    note.className = 'mock-note';
    note.textContent = `Preview (no server) · ${scenario}`;
    document.body.appendChild(note);
  });
}());
