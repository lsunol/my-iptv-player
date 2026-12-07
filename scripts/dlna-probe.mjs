#!/usr/bin/env node
// DLNA/UPnP AV probe for Open IPTV (no dependencies). Output is redacted:
// stream URLs are never printed in full (only kind + host-less shape), and
// user/password/token never appear.
//
//   node scripts/dlna-probe.mjs --search
//   node scripts/dlna-probe.mjs --send <ip> --url-file <file> --kind hls|ts|mp4
//
// <file> is a text file with one URL, or an .m3u (the first entry whose path
// matches --kind is used; if none matches, the first URL is used and flagged).
import dgram from 'node:dgram';
import os from 'node:os';
import fs from 'node:fs';
import http from 'node:http';

const args = process.argv.slice(2);
const opt = (n) => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : undefined; };
const has = (n) => args.includes(n);

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');
const tag = (xml, name) => {
  const m = new RegExp(`<(?:\\w+:)?${name}[^>]*>([\\s\\S]*?)</(?:\\w+:)?${name}>`, 'i').exec(xml);
  return m ? m[1].trim() : undefined;
};

function localIPv4() {
  const out = [];
  for (const list of Object.values(os.networkInterfaces()))
    for (const a of list ?? [])
      if (a.family === 'IPv4' && !a.internal && /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(a.address)) out.push(a.address);
  return out;
}

async function search(ms = 4000, st = 'urn:schemas-upnp-org:device:MediaRenderer:1') {
  const found = new Map();
  const msg = Buffer.from(['M-SEARCH * HTTP/1.1', 'HOST: 239.255.255.250:1900', 'MAN: "ssdp:discover"', 'MX: 2', `ST: ${st}`, '', ''].join('\r\n'));
  const socks = [];
  for (const ip of localIPv4()) {
    const s = dgram.createSocket({ type: 'udp4', reuseAddr: true });
    s.on('error', () => {});
    s.on('message', (buf, rinfo) => {
      const h = {};
      for (const l of buf.toString('utf8').split(/\r?\n/)) { const i = l.indexOf(':'); if (i > 0) h[l.slice(0, i).trim().toLowerCase()] = l.slice(i + 1).trim(); }
      if (h.location && !found.has(h.location)) found.set(h.location, { ip: rinfo.address, location: h.location, st: h.st, server: h.server });
    });
    await new Promise((res) => s.bind(0, ip, () => { try { s.setMulticastInterface(ip); s.setMulticastTTL(2); } catch {} res(); }));
    socks.push([s, ip]);
  }
  if (!socks.length) { console.log('No private IPv4 interface found on this PC.'); return []; }
  console.log(`Searching from: ${socks.map(([, ip]) => ip).join(', ')}`);
  for (let i = 0; i < 3; i++) { for (const [s] of socks) s.send(msg, 1900, '239.255.255.250', () => {}); await sleep(400); }
  await sleep(ms);
  socks.forEach(([s]) => s.close());
  return [...found.values()];
}

function httpReq(url, { method = 'GET', headers = {}, body } = {}) {
  return new Promise((resolve) => {
    const u = new URL(url);
    const req = http.request({ host: u.hostname, port: u.port, path: u.pathname + u.search, method, headers, timeout: 6000 }, (res) => {
      let d = ''; res.setEncoding('utf8'); res.on('data', (c) => { if (d.length < 262144) d += c; });
      res.on('end', () => resolve({ status: res.statusCode, body: d }));
    });
    req.on('timeout', () => { req.destroy(); resolve({ status: 0, body: 'timeout' }); });
    req.on('error', (e) => resolve({ status: 0, body: String(e.code ?? e.message) }));
    if (body) req.write(body);
    req.end();
  });
}

async function describe(loc) {
  const r = await httpReq(loc);
  if (r.status !== 200) return null;
  const x = r.body;
  const base = tag(x, 'URLBase') ?? new URL(loc).origin + '/';
  const services = [];
  for (const m of x.matchAll(/<service>([\s\S]*?)<\/service>/gi)) {
    const s = m[1];
    const ctl = tag(s, 'controlURL');
    services.push({ type: tag(s, 'serviceType'), control: ctl && new URL(ctl, base).toString() });
  }
  return { name: tag(x, 'friendlyName'), maker: tag(x, 'manufacturer'), model: tag(x, 'modelName'), services };
}

async function soap(control, type, action, inner) {
  const body = `<?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:${action} xmlns:u="${type}">${inner}</u:${action}></s:Body></s:Envelope>`;
  const r = await httpReq(control, {
    method: 'POST',
    headers: { 'Content-Type': 'text/xml; charset="utf-8"', SOAPACTION: `"${type}#${action}"`, 'Content-Length': Buffer.byteLength(body) },
    body,
  });
  const code = tag(r.body, 'errorCode');
  return { http: r.status, err: code, desc: tag(r.body, 'errorDescription'), body: r.body };
}

const MIMES = {
  hls: ['application/vnd.apple.mpegurl', 'application/x-mpegURL', 'video/mp2t'],
  ts: ['video/mp2t', 'video/mpeg', 'video/vnd.dlna.mpeg-tts'],
  mp4: ['video/mp4'],
};
const FLAGS = 'DLNA.ORG_OP=00;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000';
const proto = (mime, variant) => variant === 0 ? `http-get:*:${mime}:${FLAGS}` : `http-get:*:${mime}:*`;

function pickUrl(file, kind) {
  const text = fs.readFileSync(file, 'utf8');
  const urls = text.split(/\r?\n/).map((l) => l.trim()).filter((l) => /^https?:\/\//i.test(l));
  const re = { hls: /\.m3u8?$/i, ts: /\.ts$/i, mp4: /\.mp4$/i }[kind];
  const pathOf = (u) => { try { return new URL(u).pathname; } catch { return u; } };
  const hit = urls.find((u) => re.test(pathOf(u)));
  if (hit) return { url: hit, matched: true };
  return urls.length === 1 || !/\.m3u/i.test(file) ? { url: urls[0], matched: false } : null;
}

const redact = (s) => s.replace(/https?:\/\/[^\s"'<>&]+/gi, '<url>');

async function main() {
  if (has('--search') || !has('--send')) {
    const list = await search();
    if (!list.length) { console.log('No MediaRenderer answered SSDP.'); return; }
    for (const d of list) {
      const info = await describe(d.location);
      const av = info?.services.find((s) => /AVTransport/i.test(s.type ?? ''));
      console.log(`- ${d.ip}  ${info?.name ?? '?'} | ${info?.maker ?? '?'} ${info?.model ?? ''} | AVTransport: ${av ? 'yes' : 'no'}`);
    }
    return;
  }
  const ip = opt('--send'), file = opt('--url-file'), kind = opt('--kind');
  if (!ip || !file || !MIMES[kind]) { console.log('Usage: --send <ip> --url-file <file> --kind hls|ts|mp4'); process.exit(2); }
  const picked = pickUrl(file, kind);
  if (!picked?.url) { console.log(`No URL of kind ${kind} in ${file}.`); process.exit(3); }
  console.log(`kind=${kind} urlMatchesKind=${picked.matched} scheme=${picked.url.split(':')[0]}`);
  const dev = (await search(3000)).find((d) => d.ip === ip);
  if (!dev) { console.log(`Renderer ${ip} did not answer SSDP.`); process.exit(4); }
  const info = await describe(dev.location);
  const av = info?.services.find((s) => /AVTransport/i.test(s.type ?? ''));
  const cm = info?.services.find((s) => /ConnectionManager/i.test(s.type ?? ''));
  if (!av?.control) { console.log('No AVTransport service.'); process.exit(5); }
  console.log(`Device: ${info.name} (${info.model})`);
  if (cm?.control) {
    const r = await soap(cm.control, cm.type, 'GetProtocolInfo', '');
    const sink = tag(r.body, 'Sink') ?? '';
    const items = sink.split(',').filter((s) => /mpeg|mp4|mp2t|hls|m3u/i.test(s));
    console.log(`Sink advertises ${sink.split(',').length} formats; video-ish: ${[...new Set(items.map((i) => i.split(':')[2]))].join(' ') || 'none'}`);
  }
  const type = av.type;
  const ctl = av.control;
  const results = [];
  for (const mime of MIMES[kind]) for (const variant of [0, 1]) {
    await soap(ctl, type, 'Stop', '<InstanceID>0</InstanceID>');
    const didl = `<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="1" parentID="0" restricted="1"><dc:title>Open IPTV probe</dc:title><upnp:class>object.item.videoItem</upnp:class><res protocolInfo="${esc(proto(mime, variant))}">${esc(picked.url)}</res></item></DIDL-Lite>`;
    const set = await soap(ctl, type, 'SetAVTransportURI', `<InstanceID>0</InstanceID><CurrentURI>${esc(picked.url)}</CurrentURI><CurrentURIMetaData>${esc(didl)}</CurrentURIMetaData>`);
    let row = { mime, pi: variant === 0 ? 'full-flags' : 'wildcard', set: set.http + (set.err ? `/${set.err}` : ''), play: '-', state: '-' };
    if (set.http === 200) {
      let play = await soap(ctl, type, 'Play', '<InstanceID>0</InstanceID><Speed>1</Speed>');
      if (play.err === '701') { await sleep(800); play = await soap(ctl, type, 'Play', '<InstanceID>0</InstanceID><Speed>1</Speed>'); }
      row.play = play.http + (play.err ? `/${play.err}` : '');
      const states = [];
      for (let i = 0; i < 4; i++) { await sleep(2500); const t = await soap(ctl, type, 'GetTransportInfo', '<InstanceID>0</InstanceID>'); states.push(tag(t.body, 'CurrentTransportState') ?? `http${t.http}`); }
      row.state = states.join('>');
    } else if ([401, 403].includes(set.http) || set.err === '606') {
      row.note = 'REJECTED: accept the prompt on the TV (or allow in Settings > General > External Device Manager)';
    }
    results.push(row);
    console.log(redact(JSON.stringify(row)));
    if (/PLAYING/.test(row.state)) break;
  }
  await soap(ctl, type, 'Stop', '<InstanceID>0</InstanceID>');
  console.log(results.some((r) => /PLAYING/.test(r.state)) ? `RESULT ${kind}: PLAYS` : `RESULT ${kind}: no candidate reached PLAYING`);
}
main();
