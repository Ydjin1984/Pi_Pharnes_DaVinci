// web tools for pi: keyless web_search + web_fetch.
// Direct DuckDuckGo/Bing first; if the local network is blocked or rate limited,
// the same search is fetched through the r.jina.ai reader (a different egress IP).

const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const JINA = 'https://r.jina.ai/';

function decodeEntities(s) {
  const named = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', mdash: '-', ndash: '-', hellip: '...', laquo: '«', raquo: '»' };
  return String(s).replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z]+);/g, function (m, k) {
    const key = String(k).toLowerCase();
    if (Object.prototype.hasOwnProperty.call(named, key)) return named[key];
    if (key.charAt(0) === '#') {
      const code = key.charAt(1) === 'x' ? parseInt(key.slice(2), 16) : parseInt(key.slice(1), 10);
      if (!isNaN(code) && code > 0 && code < 1114112) return String.fromCodePoint(code);
    }
    return m;
  });
}

function clean(html) {
  return decodeEntities(String(html).replace(/<[^>]*>/g, ' ')).replace(/\s+/g, ' ').trim();
}

async function get(url, ms) {
  const ctrl = new AbortController();
  const timer = setTimeout(function () { ctrl.abort(); }, ms || 25000);
  try {
    return await fetch(url, {
      redirect: 'follow',
      signal: ctrl.signal,
      headers: {
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.8',
        'Accept-Language': 'ru-RU,ru;q=0.9,en;q=0.8',
        'Cache-Control': 'no-cache'
      }
    });
  } finally { clearTimeout(timer); }
}

function unwrapDdg(href) {
  let h = decodeEntities(href);
  if (h.indexOf('//duckduckgo.com/l/') === 0) h = 'https:' + h;
  const m = h.match(/[?&]uddg=([^&]+)/);
  if (m) { try { return decodeURIComponent(m[1]); } catch (e) { return h; } }
  if (h.indexOf('//') === 0) return 'https:' + h;
  return h;
}

function anchors(html, classNeedle) {
  const out = [];
  const re = /<a\b([^>]*)>([\s\S]*?)<\/a>/gi;
  let m;
  while ((m = re.exec(html)) !== null) {
    const attrs = m[1] || '';
    const cls = attrs.match(/class\s*=\s*"([^"]*)"/i);
    if (!cls || cls[1].indexOf(classNeedle) === -1) continue;
    const href = attrs.match(/href\s*=\s*"([^"]*)"/i);
    if (!href) continue;
    out.push({ href: decodeEntities(href[1]), html: m[2] || '' });
  }
  return out;
}

function spans(html, classNeedle) {
  const out = [];
  const re = /<([a-z]+)\b([^>]*)>([\s\S]*?)<\/\1>/gi;
  let m;
  while ((m = re.exec(html)) !== null) {
    const attrs = m[2] || '';
    const cls = attrs.match(/class\s*=\s*"([^"]*)"/i);
    if (!cls || cls[1].indexOf(classNeedle) === -1) continue;
    out.push(clean(m[3] || ''));
  }
  return out;
}

function parseDdg(html, limit) {
  const links = anchors(html, 'result__a');
  const snips = spans(html, 'result__snippet');
  const out = [];
  for (let i = 0; i < links.length && out.length < limit; i++) {
    out.push({ title: clean(links[i].html), url: unwrapDdg(links[i].href), snippet: snips[i] || '' });
  }
  return out;
}

function parseDdgLite(html, limit) {
  const links = anchors(html, 'result-link');
  const snips = spans(html, 'result-snippet');
  const out = [];
  for (let i = 0; i < links.length && out.length < limit; i++) {
    out.push({ title: clean(links[i].html), url: unwrapDdg(links[i].href), snippet: snips[i] || '' });
  }
  return out;
}

function parseBing(html, limit) {
  const out = [];
  const re = /<li class="b_algo"([\s\S]*?)<\/li>/gi;
  let m;
  while ((m = re.exec(html)) !== null) {
    const block = m[1] || '';
    const a = block.match(/<h2[^>]*>\s*<a\b([^>]*)>([\s\S]*?)<\/a>/i);
    if (!a) continue;
    const href = (a[1] || '').match(/href\s*=\s*"([^"]*)"/i);
    if (!href) continue;
    const url = decodeEntities(href[1]);
    if (url.indexOf('http') !== 0) continue;
    if (url.indexOf('bing.com/ck/a') !== -1) continue;
    const p = block.match(/<p[^>]*>([\s\S]*?)<\/p>/i);
    out.push({ title: clean(a[2]), url: url, snippet: p ? clean(p[1]) : '' });
    if (out.length >= limit) break;
  }
  return out;
}
// markdown from the reader proxy: "## [Title](url)" followed by snippet lines
function parseReaderMarkdown(md, limit) {
  const lines = String(md).split('\n');
  const out = [];
  let i = 0;
  while (i < lines.length && out.length < limit) {
    const m = lines[i].match(/^#{2,3}\s*\[(.+?)\]\((\S+?)\)\s*$/);
    if (!m) { i++; continue; }
    const title = m[1].replace(/\s+/g, ' ').trim();
    const url = unwrapDdg(m[2]);
    const snip = [];
    let j = i + 1;
    while (j < lines.length && snip.join(' ').length < 300) {
      const ln = lines[j];
      if (/^#{2,3}\s/.test(ln)) break;
      const t = ln.replace(/!\[[^\]]*\]\([^)]*\)/g, ' ').trim();
      if (t && t.indexOf('](') === -1) snip.push(t);
      j++;
    }
    if (url.indexOf('http') === 0) out.push({ title: title, url: url, snippet: snip.join(' ').replace(/\s+/g, ' ').trim().slice(0, 300) });
    i = j;
  }
  return out;
}
export async function webSearch(query, limit) {
  const n = Math.max(1, Math.min(Number(limit) || 8, 20));
  const raw = String(query || '').trim();
  if (!raw) throw new Error('empty query');
  const q = encodeURIComponent(raw);
  const errors = [];

  const direct = [
    { name: 'duckduckgo', url: 'https://html.duckduckgo.com/html/?q=' + q, parse: parseDdg },
    { name: 'duckduckgo-lite', url: 'https://lite.duckduckgo.com/lite/?q=' + q, parse: parseDdgLite },
    { name: 'bing', url: 'https://www.bing.com/search?q=' + q + '&count=' + n, parse: parseBing }
  ];

  for (const engine of direct) {
    try {
      const res = await get(engine.url, 20000);
      if (!res.ok) { errors.push(engine.name + ' HTTP ' + res.status); continue; }
      const rows = engine.parse(await res.text(), n);
      if (rows.length) return { engine: engine.name, query: raw, results: rows };
      errors.push(engine.name + ': no results');
    } catch (e) { errors.push(engine.name + ': ' + String(e && e.message ? e.message : e)); }
  }

  const proxied = [
    { name: 'reader:duckduckgo', url: JINA + 'https://html.duckduckgo.com/html/?q=' + q },
    { name: 'reader:bing', url: JINA + 'https://www.bing.com/search?q=' + q }
  ];
  for (const engine of proxied) {
    try {
      const res = await get(engine.url, 45000);
      if (!res.ok) { errors.push(engine.name + ' HTTP ' + res.status); continue; }
      const rows = parseReaderMarkdown(await res.text(), n);
      if (rows.length) return { engine: engine.name, query: raw, results: rows };
      errors.push(engine.name + ': no results');
    } catch (e) { errors.push(engine.name + ': ' + String(e && e.message ? e.message : e)); }
  }

  throw new Error('web search failed (' + errors.join('; ') + ')');
}

export async function webFetch(url, maxChars) {
  const target = String(url || '').trim();
  if (!/^https?:\/\//i.test(target)) throw new Error('url must start with http:// or https://');
  const cap = Math.max(500, Math.min(Number(maxChars) || 12000, 60000));

  let direct = null;
  let directError = '';
  try {
    const res = await get(target, 25000);
    const type = String(res.headers.get('content-type') || '');
    const rawText = await res.text();
    if (!/html|xml/i.test(type)) {
      const truncatedRaw = rawText.length > cap;
      direct = { url: res.url || target, status: res.status, contentType: type, truncated: truncatedRaw, text: truncatedRaw ? rawText.slice(0, cap) : rawText };
    } else {
      let body = rawText
        .replace(/<script[\s\S]*?<\/script>/gi, ' ')
        .replace(/<style[\s\S]*?<\/style>/gi, ' ')
        .replace(/<noscript[\s\S]*?<\/noscript>/gi, ' ')
        .replace(/<!--[\s\S]*?-->/g, ' ');
      const titleM = body.match(/<title[^>]*>([\s\S]*?)<\/title>/i);
      const title = titleM ? clean(titleM[1]) : '';
      body = body
        .replace(/<\/(p|div|section|article|li|tr|h[1-6]|header|footer|blockquote|pre)>/gi, '\n')
        .replace(/<br\s*\/?>/gi, '\n')
        .replace(/<[^>]*>/g, ' ');
      body = decodeEntities(body).replace(/[ \t\u00a0]+/g, ' ').replace(/\n[ ]+/g, '\n').replace(/\n\s*\n\s*\n+/g, '\n\n').trim();
      const truncated = body.length > cap;
      direct = { url: res.url || target, status: res.status, title: title, contentType: type, truncated: truncated, text: truncated ? body.slice(0, cap) : body };
    }
  } catch (e) { directError = String(e && e.message ? e.message : e); }

  const blocked = !direct || direct.status >= 400 || (direct.text || '').length < 300;
  if (blocked) {
    try {
      const res = await get(JINA + target, 45000);
      if (res.ok) {
        const md = await res.text();
        const titleM = md.match(/^Title:\s*(.+)$/m);
        const cut = md.replace(/^(Title|URL Source):.*$/gm, '').trim();
        const truncated = cut.length > cap;
        return { url: target, status: 200, title: titleM ? titleM[1].trim() : (direct && direct.title) || '', contentType: 'text/markdown', via: 'reader', truncated: truncated, text: truncated ? cut.slice(0, cap) : cut };
      }
    } catch (e) { directError = directError + '; reader: ' + String(e && e.message ? e.message : e); }
    if (!direct) throw new Error('fetch failed: ' + directError);
  }
  return direct;
}

export default function (pi) {
  pi.registerTool({
    name: 'web_search',
    label: 'web_search',
    description: 'Search the live web. Use it whenever the answer depends on current facts: versions, release notes, prices, news, docs, dates, people, companies. Never answer such questions from memory. Returns titles, urls and snippets; use web_fetch to read a page.',
    parameters: {
      type: 'object',
      properties: {
        query: { type: 'string', description: 'Search query, in the language of the sources you expect.' },
        limit: { type: 'integer', description: 'How many results (1-20, default 8).', minimum: 1, maximum: 20 }
      },
      required: ['query']
    },
    execute: async function (toolCallId, params) {
      const out = await webSearch(params.query, params.limit);
      const lines = out.results.map(function (r, i) {
        return (i + 1) + '. ' + r.title + '\n   ' + r.url + (r.snippet ? '\n   ' + r.snippet : '');
      });
      return { content: [{ type: 'text', text: 'engine: ' + out.engine + '\nquery: ' + out.query + '\n\n' + lines.join('\n\n') }], details: out };
    }
  });

  pi.registerTool({
    name: 'web_fetch',
    label: 'web_fetch',
    description: 'Fetch one http(s) URL and return its readable text. Falls back to a reader proxy when the site blocks this machine. Use after web_search, or when the user gives a link.',
    parameters: {
      type: 'object',
      properties: {
        url: { type: 'string', description: 'Absolute http:// or https:// URL.' },
        max_chars: { type: 'integer', description: 'Maximum characters of text (500-60000, default 12000).', minimum: 500, maximum: 60000 }
      },
      required: ['url']
    },
    execute: async function (toolCallId, params) {
      const page = await webFetch(params.url, params.max_chars);
      const head = 'url: ' + (page.url || params.url) + '\nstatus: ' + page.status + (page.title ? '\ntitle: ' + page.title : '') + (page.via ? '\nvia: ' + page.via : '') + (page.truncated ? '\n(truncated)' : '');
      return { content: [{ type: 'text', text: head + '\n\n' + page.text }], details: page };
    }
  });
}
