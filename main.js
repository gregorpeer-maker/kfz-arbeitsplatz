// KFZ-Arbeitsplatz – Windows-App. Start mit dem Arbeitsplatz; der Timer ist ein rahmenloses, durchsichtiges
// Fenster, das in der Mini-Ansicht immer im Vordergrund bleibt und erst auf Knopfdruck aufgeht.
const { app, BrowserWindow, ipcMain, screen, net, shell } = require('electron');
const path = require('path');
const fs = require('fs');

const SIZES = [[260, 195], [340, 250], [460, 340]];   // Mini-Ansicht: klein, mittel, groß
let win = null, ws = null, miniWin = null, mode = 'widget', pos = null;
const posFile = () => path.join(app.getPath('userData'), 'fenster.json');

function loadPos() {
  try { const p = JSON.parse(fs.readFileSync(posFile(), 'utf8')); if (Number.isFinite(p.x) && Number.isFinite(p.y)) pos = p; } catch (e) {}
}
function savePos() { try { fs.writeFileSync(posFile(), JSON.stringify(pos)); } catch (e) {} }

function widgetBounds(size) {
  const [width, height] = SIZES[size] || SIZES[1];
  const visible = pos && screen.getAllDisplays().some(d => {
    const a = d.workArea;
    return pos.x >= a.x - width + 60 && pos.x <= a.x + a.width - 60 && pos.y >= a.y && pos.y <= a.y + a.height - 60;
  });
  if (visible) return { x: pos.x, y: pos.y, width, height };
  const a = screen.getPrimaryDisplay().workArea;      // Standard: unten rechts
  return { x: a.x + a.width - width - 24, y: a.y + a.height - height - 24, width, height };
}

function setMode(m, size) {
  if (!win) return;
  mode = m === 'plan' || m === 'full' ? m : 'widget';
  if (mode === 'full') {                               // Vollbild: ganzer Bildschirm inklusive Taskleiste
    win.setAlwaysOnTop(true, 'screen-saver');
    win.setBounds(screen.getDisplayMatching(win.getBounds()).bounds);
  } else if (mode === 'widget') {
    win.setAlwaysOnTop(true, 'screen-saver');          // auch über Vollbild-Präsentationen
    win.setBounds(widgetBounds(size));
  } else {
    const a = screen.getDisplayMatching(win.getBounds()).workArea;
    const width = Math.min(1100, a.width - 60), height = Math.min(800, a.height - 60);
    win.setAlwaysOnTop(false);
    win.setBounds({ x: Math.round(a.x + (a.width - width) / 2), y: Math.round(a.y + (a.height - height) / 2), width, height });
  }
}

// Links nach außen (z. B. Digitales Register) im normalen Browser öffnen
function extern(w) {
  w.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:\/\//i.test(url)) shell.openExternal(url);
    return { action: 'deny' };
  });
}

// Timer-Fenster bei Bedarf anlegen; fn läuft, sobald die Seite bereit ist
function openTimer(fn) {
  if (win) { if (fn) fn(); win.show(); win.focus(); return; }
  loadPos();
  win = new BrowserWindow({
    ...widgetBounds(1), frame: false, transparent: true, backgroundColor: '#00000000',
    resizable: false, maximizable: false, fullscreenable: false, alwaysOnTop: true, show: false,
    title: 'Unterrichtstimer',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), backgroundThrottling: false },
  });
  win.removeMenu();
  extern(win);
  win.loadFile(path.join(__dirname, 'timer.html'));
  win.once('ready-to-show', () => win.show());
  if (fn) win.webContents.once('did-finish-load', fn);
  const remember = () => { if (mode === 'widget' && win) { const [x, y] = win.getPosition(); pos = { x, y }; savePos(); } };
  win.on('moved', remember);
  win.on('close', remember);
  win.on('closed', () => { win = null; });
  win.on('focus', () => win.flashFrame(false));
}

// Mini-Ansicht des Arbeitsplatzes: rahmenlos, durchsichtig, immer vorne. Größe über einen Griff in der Seite
// (durchsichtige Fenster lassen sich unter Windows am Rand nicht zuverlässig vergrößern), Position und Größe werden gemerkt.
const miniDatei = () => path.join(app.getPath('userData'), 'mini.json');
function openMini() {
  if (miniWin) { miniWin.show(); miniWin.focus(); return; }
  let b = null;
  try { b = JSON.parse(fs.readFileSync(miniDatei(), 'utf8')); } catch (e) {}
  const a = screen.getPrimaryDisplay().workArea;
  const sichtbar = b && screen.getAllDisplays().some(d => { const w = d.workArea; return b.x >= w.x - b.width + 60 && b.x <= w.x + w.width - 60 && b.y >= w.y && b.y <= w.y + w.height - 60; });
  if (!sichtbar) b = { width: 380, height: 210, x: a.x + a.width - 380 - 24, y: a.y + 24 };
  miniWin = new BrowserWindow({
    ...b, frame: false, transparent: true, backgroundColor: '#00000000', resizable: false, maximizable: false, fullscreenable: false,
    alwaysOnTop: true, show: false, title: 'KFZ-Arbeitsplatz · Mini',
    webPreferences: { preload: path.join(__dirname, 'preload.js'), backgroundThrottling: false },
  });
  miniWin.setAlwaysOnTop(true, 'screen-saver');   // auch über Vollbild-Präsentationen
  miniWin.removeMenu();
  extern(miniWin);
  miniWin.loadFile(path.join(__dirname, 'index.html'), { hash: '/mini' });
  miniWin.once('ready-to-show', () => miniWin.show());
  const merken = () => { if (miniWin) try { fs.writeFileSync(miniDatei(), JSON.stringify(miniWin.getBounds())); } catch (e) {} };
  miniWin.on('moved', merken); miniWin.on('resized', merken); miniWin.on('close', merken);
  miniWin.on('closed', () => { miniWin = null; });
}

// Arbeitsplatz: Hauptfenster
function openWorkplace() {
  if (ws) { if (ws.isMinimized()) ws.restore(); ws.show(); ws.focus(); return; }
  const a = screen.getPrimaryDisplay().workArea;
  ws = new BrowserWindow({
    width: Math.min(1280, a.width - 40), height: Math.min(860, a.height - 40), title: 'KFZ-Arbeitsplatz', backgroundColor: '#000000', show: false,
    webPreferences: { preload: path.join(__dirname, 'preload.js'), backgroundThrottling: false },
  });
  ws.removeMenu();
  extern(ws);
  ws.loadFile(path.join(__dirname, 'index.html'));
  ws.once('ready-to-show', () => { ws.maximize(); ws.show(); });
  ws.on('closed', () => { ws = null; });
}

ipcMain.on('mode', (e, m, size) => setMode(m, size));
ipcMain.on('arbeitsplatz', openWorkplace);
ipcMain.on('mini', openMini);
ipcMain.on('mini-groesse', (e, w, h) => {   // Größengriff im Mini-Fenster
  if (!miniWin || e.sender !== miniWin.webContents) return;
  const b = miniWin.getBounds();
  miniWin.setBounds({ x: b.x, y: b.y, width: Math.max(220, Math.min(1400, Math.round(+w) || b.width)), height: Math.max(110, Math.min(900, Math.round(+h) || b.height)) });
  try { fs.writeFileSync(miniDatei(), JSON.stringify(miniWin.getBounds())); } catch (x) {}
});
// WebUntis-Stundenplan (iCal) abrufen: im Hauptprozess, weil der Browser-Teil vom Server gesperrt wird
ipcMain.handle('ical', async (e, url) => {
  if (!/^https:\/\/\S+$/i.test(String(url))) throw new Error('Der Link muss mit https:// beginnen.');
  const r = await net.fetch(url, { cache: 'no-store' });
  if (!r.ok) throw new Error('WebUntis antwortet mit Fehler ' + r.status + '. Ist der Link noch gültig?');
  const t = await r.text();
  if (t.length > 10e6 || !t.includes('BEGIN:VCALENDAR')) throw new Error('Das ist kein Kalender (iCal).');
  return t;
});
ipcMain.on('timer', (e, ende, titel) => {   // Arbeitsplatz -> Timer: öffnen und Stundenende übernehmen
  openTimer(() => { if (win && ende) win.webContents.send('auftrag', String(ende || ''), String(titel || '')); });
});
// ✕ im Timer schließt nur den Timer; ohne Arbeitsplatz endet das Programm
ipcMain.on('quit', e => { if (win && e.sender === win.webContents && ws) win.close(); else app.quit(); });
// Pausenbeginn: Timer nach vorne holen und in der Taskleiste blinken lassen, ohne den Fokus zu stehlen
ipcMain.on('aufmerksam', () => {
  if (!win) return;
  if (!win.isVisible()) win.showInactive();
  win.moveTop();
  if (!win.isFocused()) win.flashFrame(true);
});

if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on('second-instance', openWorkplace);
  app.setAppUserModelId('Unterrichtstimer');   // nötig für Windows-Mitteilungen
  app.whenReady().then(openWorkplace);
  app.on('window-all-closed', () => app.quit());
}
