// Локальный стенд для тестов browser-cdp: страницы лежат в ./pages,
// длинная страница собирается на лету.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PAGES = path.join(HERE, 'pages');

function longPage() {
  const parts = [
    '<!doctype html><html lang="ru"><head><meta charset="utf-8"><title>Длинная страница</title></head>',
    '<body><main><h1>Длинная страница</h1>'
  ];
  for (let i = 1; i <= 900; i++) {
    parts.push('<p>Абзац номер ' + i + ': длинный текст для проверки пагинации. ' + 'слово '.repeat(12) + '</p>');
  }
  parts.push('</main></body></html>');
  return parts.join('\n');
}

function pageFile(name) {
  return path.join(PAGES, name);
}

export function makeServer(options = {}) {
  const remote = options.remote || '';
  return http.createServer((req, res) => {
    const raw = String(req.url || '/').split('?')[0];
    if (raw === '/long') {
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
      res.end(longPage());
      return;
    }
    const name = raw === '/' ? 'index.html' : raw.replace(/^\/+/, '') + '.html';
    if (!/^[a-z0-9-]+\.html$/i.test(name)) {
      res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' });
      res.end('нет такой страницы');
      return;
    }
    let html;
    try {
      html = fs.readFileSync(pageFile(name), 'utf8');
    } catch {
      res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' });
      res.end('нет такой страницы');
      return;
    }
    if (html.includes('__REMOTE__')) html = html.replace(/__REMOTE__/g, remote);
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
    res.end(html);
  });
}

export async function startServers() {
  const remoteServer = makeServer();
  await new Promise((resolve) => remoteServer.listen(0, '127.0.0.1', resolve));
  const remoteOrigin = 'http://127.0.0.1:' + remoteServer.address().port;
  const mainServer = makeServer({ remote: remoteOrigin });
  await new Promise((resolve) => mainServer.listen(0, '127.0.0.1', resolve));
  const mainOrigin = 'http://127.0.0.1:' + mainServer.address().port;
  return {
    main: mainOrigin,
    remote: remoteOrigin,
    close() {
      mainServer.close();
      remoteServer.close();
    }
  };
}
