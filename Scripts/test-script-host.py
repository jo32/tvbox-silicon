#!/usr/bin/env python3
"""Exercise the bundled script host protocol without external network access."""
import json
import pathlib
import subprocess
import tempfile
import time

root = pathlib.Path(__file__).resolve().parents[1]
host = root / 'build/ScriptHost'
with tempfile.TemporaryDirectory() as folder:
    job = pathlib.Path(folder)
    source = job / 'fixture.js'
    source.write_text('''
import {load} from 'lib/cheerio.min.js';
let selected = '';
export default {
  init() { local.set('test', 'runs', Number(local.get('test', 'runs') || 0) + 1); },
  home() { return {class: [{type_id: String(local.get('test', 'runs')), type_name: load('<b>title</b>')('b').text()}], list: [{vod_id: 'fallback'}]}; },
  homeVod() { return Number(local.get('test', 'runs')) === 1 ? JSON.stringify({list: [{vod_id: 'recommended', vod_name: 'Recommendation'}]}) : ''; },
  category(tid, pg, filter, extend) { return {list: [{vod_id: tid + '-' + pg, vod_name: JSON.stringify(extend)}]}; },
  detail(id) { selected = id; return {list: [{vod_id: id}]}; },
  play() { return {url: 'https://example.com/' + selected + '.mp4', parse: 0}; },
  proxy(params) {
    if (params.k === 'address') return [200, 'text/plain', getProxy(true)];
    if (params.k === 'base64') return [200, 'image/png', 'iVBORw0=', null, 1];
    if (params.k === 'bytes') return [200, 'image/jpeg', Buffer.from([255, 216, 255])];
    if (params.k === 'encoded') {
      // Spiders can stringify bytes as comma-separated numbers if the view belongs to another realm.
      const bytes = new TextEncoder().encode('A映🌱');
      return [200, 'application/octet-stream', bytes instanceof Uint8Array ? bytes : String(bytes)];
    }
    if (params.k === 'list') return [200, 'image/jpeg', [1, 2, 255]];
    return [302, 'text/plain', '', {Location: 'https://example.com/plain.jpg'}];
  },
  search() { return {list: pdfa('<div><a href="/one">One</a><a href="/two">Two</a></div>', 'div&&a').map(html => ({vod_id: pd(html, 'a&&href', 'https://example.com'), vod_name: pdfh(html, 'a&&Text')}))}; }
};
''')
    request = job / 'request.json'
    request.write_text(json.dumps(dict(script=str(source), cache=str(job), api='https://fixture.example/spider.js', key='fixture')))
    def wait(file):
        until = time.monotonic() + 10
        while time.monotonic() < until:
            if file.exists(): return json.loads(file.read_text())
            time.sleep(.02)
        raise AssertionError('Host timed out: ' + str(file))
    for run in (1, 2):
        (job / 'ready.json').unlink(missing_ok=True)
        with open(job / 'log', 'w') as log:
            process = subprocess.Popen([str(host / 'node'), '--no-warnings', '--experimental-vm-modules', str(host / 'host.mjs'), '--serve', str(request)], stdin=subprocess.PIPE, stdout=log, stderr=log, text=True)
            try:
                assert wait(job / 'ready.json') == {'ready': True}
                counter = 0
                def call(params):
                    global counter
                    counter += 1
                    ident = f'{run}-{counter}'
                    process.stdin.write(json.dumps(dict(id=ident, params=params)) + '\n'); process.stdin.flush()
                    result = wait(job / 'responses' / (ident + '.json'))
                    assert 'error' not in result, result
                    return json.loads(result['result'])
                home = call({})
                assert home['class'][0] == {'type_id': str(run), 'type_name': 'title'}
                assert home['list'][0] == ({'vod_id': 'recommended', 'vod_name': 'Recommendation'} if run == 1 else {'vod_id': 'fallback'})
                assert call({'t': 'movie', 'pg': '2', 'filters': json.dumps({'area': '美国'})})['list'] == [{'vod_id': 'movie-2', 'vod_name': '{"area":"美国"}'}]
                assert call({'t': 'movie', 'pg': '1'})['list'] == [{'vod_id': 'movie-1', 'vod_name': '{}'}]
                # Addresses under getProxy() come back to the spider's proxy(params) (SpiderProxy.swift).
                import base64
                proxied = lambda k: call({'proxy': 'do=js&siteKey=fixture&k=' + k})
                assert base64.b64decode(proxied('address')['body']) == b'http://127.0.0.1:9978/proxy?do=js&siteKey=fixture'
                assert proxied('base64') == {'status': 200, 'mime': 'image/png', 'body': 'iVBORw0='}
                assert base64.b64decode(proxied('bytes')['body']) == bytes([255, 216, 255])
                assert base64.b64decode(proxied('encoded')['body']) == 'A映🌱'.encode('utf-8')
                assert base64.b64decode(proxied('list')['body']) == bytes([1, 2, 255])
                assert proxied('moved') == {'status': 302, 'mime': 'text/plain', 'body': '', 'location': 'https://example.com/plain.jpg'}
                call({'ids': 'chosen'})
                assert call({'play': 'opaque'})['url'] == 'https://example.com/chosen.mp4'
                assert call({'wd': 'test'})['list'] == [{'vod_id':'https://example.com/one', 'vod_name':'One'}, {'vod_id':'https://example.com/two', 'vod_name':'Two'}]
                process.stdin.close()
                assert process.wait(timeout=5) == 0
            finally:
                if process.poll() is None: process.kill(); process.wait()

# A spider that exports no `search` finds nothing, as on FongMi; a missing method a page needs is still an error.
with tempfile.TemporaryDirectory() as folder:
    job = pathlib.Path(folder)
    source = job / 'nosearch.js'
    source.write_text("export default { home() { return {class: []}; } };\n")
    def once(params):
        request = job / 'request.json'
        request.write_text(json.dumps(dict(script=str(source), cache=str(job), api='https://fixture.example/nosearch.js', key='nosearch', params=params)))
        out = subprocess.run([str(host / 'node'), '--no-warnings', '--experimental-vm-modules', str(host / 'host.mjs'), str(request)], capture_output=True, text=True, timeout=20)
        return json.loads(out.stdout.strip().splitlines()[-1])
    found = once({'wd': 'test', 'pg': '1'})
    assert 'error' not in found and json.loads(found['result']) == {'list': []}, found
    assert 'does not implement detail' in once({'ids': '1'}).get('error', ''), 'detail'

# A CatPawOpen bundle (猫源): a search that finds nothing may answer HTTP 404, which is no results rather than a failure.
with tempfile.TemporaryDirectory() as folder:
    job = pathlib.Path(folder)
    bundle = job / 'index.js'
    bundle.write_text("""
exports.start = async () => {
  const server = globalThis.catServerFactory((req, res) => {
    let body = '';
    req.on('data', chunk => body += chunk);
    req.on('end', () => {
      const reply = (status, value) => { res.writeHead(status, {'content-type': 'application/json'}); res.end(JSON.stringify(value)); };
      // A site without an init route (#446) answers it 404 and serves the rest.
      if (req.url === '/spider/noinit/3/init') return reply(404, {error: '站点或接口不存在: noinit/init'});
      if (req.url === '/spider/noinit/3/home') return reply(200, {class: [{type_id: '1', type_name: 'Films'}], list: []});
      // Slow sources: an init that takes a moment (counted) and a one-second search.
      if (/^\\/spider\\/slow\\d\\/3\\/init$/.test(req.url)) { globalThis.inits = (globalThis.inits || 0) + 1; return setTimeout(() => reply(200, {}), 200); }
      if (/^\\/spider\\/slow\\d\\/3\\/search$/.test(req.url)) return setTimeout(() => reply(200, {list: [{vod_id: req.url, vod_name: 'Slow'}]}), 1000);
      if (req.url === '/spider/slow0/3/home') return reply(200, {class: [], list: [], inits: globalThis.inits});
      if (req.url.endsWith('/init')) return reply(200, {});
      if (req.url === '/spider/site/3/home') return reply(500, {message: 'home broke'});
      // Danmaku as the 9280.kstore.vip bundle finds it (#506): after a play it asks the app what plays, then sends the
      // address of the comments.
      if (req.url === '/spider/site/3/detail') return reply(200, {list: [{vod_id: 'v', vod_name: 'Show', vod_play_from: 'line$$$other',
        vod_play_url: '第1集$ep1#第2集$ep2$$$第1集$o1'}]});
      if (req.url === '/spider/site/3/play') {
        const ask = async message => (await fetch(`http://127.0.0.1:${globalThis.catDartServerPort()}/msg`, {method: 'POST',
          headers: {'content-type': 'application/json'}, body: JSON.stringify(message)})).json();
        const {id} = JSON.parse(body);
        if (id === 'o1') {
          const url = `http://127.0.0.1:${globalThis.catDartServerPort()}/comments`;
          return ask({action: 'danmuPush', opt: {url}}).then(() => reply(200, {}));
        }
        if (id === 'ep1') {
          const comments = require('node:http').createServer();
          return comments.listen(0, '127.0.0.1', async () => {
            const port = comments.address().port;
            await ask({action: 'danmuPush', opt: {url: `http://localhost:${port}/comments`}});
            reply(200, {port});
          });
        }
        setTimeout(async () => {
          globalThis.info = await ask({action: 'getPlayInfo', opt: {}});
          await ask({action: 'danmuPush', opt: {url: `http://127.0.0.1:${server.address().port}/danmu/auto?name=Show&episode=2`}});
        }, 300);
        return reply(200, {parse: 0, url: 'https://example.com/ep2.m3u8'});
      }
      if (req.url === '/spider/site/3/category') return reply(200, {list: [], info: globalThis.info});
      // A source whose search returns nothing answers 200 with an empty body.
      if (req.url === '/spider/blank/3/search') { res.writeHead(200); return res.end(); }
      // A site connection the far end dropped fails at once ("socket hang up"); the next try works.
      if (req.url === '/spider/stale/3/search') return (globalThis.stale = (globalThis.stale || 0) + 1) === 1
        ? reply(500, {message: 'socket hang up'}) : reply(200, {list: [{vod_id: '2', vod_name: 'Fresh'}]});
      // A server that drops every request does so slowly, and is asked once.
      if (req.url === '/spider/dead/3/search') { globalThis.dead = (globalThis.dead || 0) + 1; return setTimeout(() => reply(500, {message: 'socket hang up'}), 2700); }
      if (req.url === '/spider/dead/3/home') return reply(200, {class: [], list: [], asked: globalThis.dead});
      if (req.url === '/spider/site/3/search') {
        const {wd} = JSON.parse(body);
        if (wd === 'found') return reply(200, {list: [{vod_id: '1', vod_name: 'Found'}]});
        return reply(404, {statusCode: 404, message: 'Request failed with status code 404'});
      }
      reply(404, {message: `Route ${req.method}:${req.url} not found`});
    });
  });
  server.listen();
};
""")
    request = job / 'request.json'
    request.write_text(json.dumps(dict(script=str(bundle), cache=str(job), api='http://127.0.0.1:9/index.js', key='site', catPawOpen=True)))
    with open(job / 'log', 'w') as log:
        process = subprocess.Popen([str(host / 'node'), '--no-warnings', '--experimental-vm-modules', str(host / 'host.mjs'), '--serve', str(request)], stdin=subprocess.PIPE, stdout=log, stderr=log, text=True)
        try:
            assert wait(job / 'ready.json') == {'ready': True}
            def answer(ident, params):
                process.stdin.write(json.dumps(dict(id=ident, params=params)) + '\n'); process.stdin.flush()
                return wait(job / 'responses' / (ident + '.json'))
            assert json.loads(answer('found', {'catPawOpen': '/spider/site/3', 'wd': 'found'})['result'])['list'] == [{'vod_id': '1', 'vod_name': 'Found'}]
            assert json.loads(answer('none', {'catPawOpen': '/spider/site/3', 'wd': 'nothing'})['result'])['list'] == []
            assert json.loads(answer('nosearch', {'catPawOpen': '/spider/other/3', 'wd': 'x'})['result'])['list'] == []
            assert json.loads(answer('blank', {'catPawOpen': '/spider/blank/3', 'wd': 'x'})['result'])['list'] == []
            assert json.loads(answer('stale', {'catPawOpen': '/spider/stale/3', 'wd': 'x'})['result'])['list'] == [{'vod_id': '2', 'vod_name': 'Fresh'}]
            assert 'socket hang up' in answer('dead', {'catPawOpen': '/spider/dead/3', 'wd': 'x'})['error']
            assert json.loads(answer('deadhome', {'catPawOpen': '/spider/dead/3'})['result'])['asked'] == 1
            assert json.loads(answer('noinit', {'catPawOpen': '/spider/noinit/3'})['result'])['class'] == [{'type_id': '1', 'type_name': 'Films'}]
            # Global Search asks a bundle's sources side by side (`SearchWidths`): eight one-second searches answer
            # together, not in eight seconds, and two calls to a source that arrive together share its one init.
            started = time.monotonic()
            for n in range(8):
                process.stdin.write(json.dumps(dict(id=f'slow{n}', params={'catPawOpen': f'/spider/slow{n % 4}/3', 'wd': 'x'})) + '\n')
            process.stdin.flush()
            for n in range(8):
                assert json.loads(wait(job / 'responses' / f'slow{n}.json')['result'])['list'][0]['vod_name'] == 'Slow'
            assert time.monotonic() - started < 3, f'side-by-side searches took {time.monotonic() - started:.1f} s'
            assert json.loads(answer('inits', {'catPawOpen': '/spider/slow0/3'})['result'])['inits'] == 4
            # Danmaku (#506): the host names the play from the detail, answers what plays, keeps the address sent back,
            # and says while one may still come; for an episode not playing, the bundle's /danmu/auto at once.
            answer('detail', {'catPawOpen': '/spider/site/3', 'ids': 'v'})
            answer('play', {'catPawOpen': '/spider/site/3', 'play': 'ep2', 'flag': 'line'})
            danmaku = lambda ident, episode: json.loads(answer(ident, {'catDanmaku': '1', 'name': 'Show', 'episode': episode})['result'])
            assert danmaku('danmaku1', '第2集')['pending'] is True
            time.sleep(0.8)
            pushed = danmaku('danmaku2', '第2集')
            assert pushed['pushed'] is True and pushed['pending'] is False and pushed['url'].endswith('/danmu/auto?name=Show&episode=2'), pushed
            other = danmaku('danmaku3', '第1集')
            assert other['pushed'] is False and other['pending'] is False and other['url'].endswith('/danmu/auto?name=Show&episode=%E7%AC%AC1%E9%9B%86'), other
            assert json.loads(answer('info', {'catPawOpen': '/spider/site/3', 't': '1'})['result'])['info'] == {'title': 'Show', 'episodeName': '第2集', 'flag': 'line'}
            port = json.loads(answer('play1', {'catPawOpen': '/spider/site/3', 'play': 'ep1'})['result'])['port']
            assert danmaku('danmaku4', '第1集') == {'pushed': True, 'pending': False, 'url': f'http://127.0.0.1:{port}/comments'}
            answer('otherline', {'catPawOpen': '/spider/site/3', 'play': 'o1'})
            assert danmaku('danmaku5', '第1集')['pushed'] is False
            home = answer('home', {'catPawOpen': '/spider/site/3'})
            assert 'home broke' in json.dumps(home, ensure_ascii=False), home
            process.stdin.close()
            assert process.wait(timeout=5) == 0
        finally:
            if process.poll() is None: process.kill(); process.wait()
print('Script host checks passed: modules, HTML parsing, persistent state, restart preferences, response protocol, CatPawOpen searches, sites without init and danmaku.')

# The viewer's cookies (Source Variables › Cookies, SourceCookies.swift) come with a command's `drives` under '@cookies':
# requests to their site send them in place of the request's own cookie of that name, and `ENV` doesn't show them.
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class CookieEcho(BaseHTTPRequestHandler):
    def do_GET(self):
        body = (self.headers.get('Cookie') or '').encode()
        self.send_response(200); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *args): pass

echo = ThreadingHTTPServer(('127.0.0.1', 0), CookieEcho)
threading.Thread(target=echo.serve_forever, daemon=True).start()
with tempfile.TemporaryDirectory() as folder:
    job = pathlib.Path(folder)
    source = job / 'cookies.js'
    source.write_text('''
export default {
  search(key) {
    return {list: [
      {vod_id: 'own', vod_name: req(key + 'a', {headers: {cookie: 'b=source; keep=1'}}).content},
      {vod_id: 'plain', vod_name: req(key + 'b').content},
      {vod_id: 'env', vod_name: ENV.get('@cookies', 'hidden')}]};
  }
};
''')
    request = job / 'request.json'
    request.write_text(json.dumps(dict(script=str(source), cache=str(job), api='https://fixture.example/cookies.js', key='cookies')))
    with open(job / 'log', 'w') as log:
        process = subprocess.Popen([str(host / 'node'), '--no-warnings', '--experimental-vm-modules', str(host / 'host.mjs'), '--serve', str(request)], stdin=subprocess.PIPE, stdout=log, stderr=log, text=True)
        try:
            assert wait(job / 'ready.json') == {'ready': True}
            base = f'http://127.0.0.1:{echo.server_port}/'
            cookies = json.dumps([['example.com', 'x', 'no'], ['127.0.0.1', 'a', '1'], ['127.0.0.1', 'b', 'viewer']])
            def names(ident, drives):
                process.stdin.write(json.dumps(dict(id=ident, params={'wd': base}, drives=drives)) + '\n'); process.stdin.flush()
                result = wait(job / 'responses' / (ident + '.json'))
                assert 'error' not in result, result
                return [item['vod_name'] for item in json.loads(result['result'])['list']]
            assert names('c1', {'@cookies': cookies}) == ['keep=1; a=1; b=viewer', 'a=1; b=viewer', 'hidden']
            # Only the command's cookies: one without them sends none.
            assert names('c2', {})[1] == ''
            process.stdin.close()
            assert process.wait(timeout=5) == 0
        finally:
            if process.poll() is None: process.kill(); process.wait()
echo.shutdown(); echo.server_close()
print('script host cookies ok')
