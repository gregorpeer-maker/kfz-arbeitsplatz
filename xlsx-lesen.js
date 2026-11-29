// Excel-Dateien (.xlsx) lesen – ohne Bibliothek. Eine .xlsx ist ein ZIP-Archiv mit XML-Dateien;
// entpackt wird mit DecompressionStream (in allen aktuellen Browsern), gelesen mit DOMParser.
// Liefert die Blätter mit ihren Zellen als Text (Formeln: zuletzt berechneter Wert).
(function () {
  'use strict';

  async function entpacken(daten) {
    const u8 = new Uint8Array(daten), dv = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
    let eocd = -1;
    for (let i = u8.length - 22; i >= Math.max(0, u8.length - 65557); i--) if (dv.getUint32(i, true) === 0x06054b50) { eocd = i; break; }
    if (eocd < 0) throw new Error('Das ist keine Excel-Datei (.xlsx).');
    const anzahl = dv.getUint16(eocd + 10, true);
    let p = dv.getUint32(eocd + 16, true);
    const dateien = {};
    for (let n = 0; n < anzahl; n++) {
      if (dv.getUint32(p, true) !== 0x02014b50) throw new Error('Die Excel-Datei ist beschädigt.');
      const methode = dv.getUint16(p + 10, true), groesse = dv.getUint32(p + 20, true);
      const nameLen = dv.getUint16(p + 28, true), extraLen = dv.getUint16(p + 30, true), kommentarLen = dv.getUint16(p + 32, true);
      const lokal = dv.getUint32(p + 42, true);
      const name = new TextDecoder().decode(u8.subarray(p + 46, p + 46 + nameLen));
      const start = lokal + 30 + dv.getUint16(lokal + 26, true) + dv.getUint16(lokal + 28, true);
      dateien[name] = { methode, daten: u8.subarray(start, start + groesse) };
      p += 46 + nameLen + extraLen + kommentarLen;
    }
    return async name => {
      const f = dateien[name]; if (!f) return null;
      if (f.methode === 0) return new TextDecoder().decode(f.daten);
      if (f.methode !== 8) throw new Error('Unbekannte Komprimierung in der Excel-Datei.');
      const strom = new Blob([f.daten]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
      return new TextDecoder().decode(await new Response(strom).arrayBuffer());
    };
  }

  const xml = t => new DOMParser().parseFromString(t, 'application/xml');
  const kinder = (el, name) => Array.from(el.getElementsByTagName(name));
  const spalteNr = ref => ref.replace(/\d+/g, '').split('').reduce((a, c) => a * 26 + c.charCodeAt(0) - 64, 0) - 1;

  async function lesen(daten) {
    const datei = await entpacken(daten);
    const wb = xml(await datei('xl/workbook.xml') || '');
    const rels = xml(await datei('xl/_rels/workbook.xml.rels') || '<r/>');
    const ziel = {};
    kinder(rels, 'Relationship').forEach(r => { ziel[r.getAttribute('Id')] = r.getAttribute('Target'); });
    const geteilt = [];
    const ss = await datei('xl/sharedStrings.xml');
    if (ss) kinder(xml(ss), 'si').forEach(si => geteilt.push(kinder(si, 't').map(t => t.textContent).join('')));
    const blaetter = [];
    for (const s of kinder(wb, 'sheet')) {
      const id = s.getAttribute('r:id') || s.getAttributeNS('http://schemas.openxmlformats.org/officeDocument/2006/relationships', 'id');
      let pfad = ziel[id] || ''; pfad = pfad.startsWith('/') ? pfad.slice(1) : 'xl/' + pfad.replace(/^\.\//, '');
      const text = await datei(pfad); if (!text) continue;
      const zeilen = [];
      kinder(xml(text), 'row').forEach(row => {
        const r = (+row.getAttribute('r') || zeilen.length + 1) - 1, z = zeilen[r] = zeilen[r] || [];
        kinder(row, 'c').forEach((c, i) => {
          const t = c.getAttribute('t'), v = c.getElementsByTagName('v')[0];
          let wert = t === 'inlineStr' ? kinder(c, 't').map(x => x.textContent).join('') : v ? v.textContent : '';
          if (t === 's') wert = geteilt[+wert] || '';
          z[c.getAttribute('r') ? spalteNr(c.getAttribute('r')) : i] = String(wert).trim();
        });
      });
      blaetter.push({ name: s.getAttribute('name'), zeilen: Array.from(zeilen, z => Array.from(z || [], x => x || '')) });
    }
    return blaetter;
  }

  window.Xlsx = { lesen };
})();
