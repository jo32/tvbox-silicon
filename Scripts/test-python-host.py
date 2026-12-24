#!/usr/bin/env python3
"""Exercise the bundled Python spider host protocol without external network access."""
import json
import pathlib
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.request

root = pathlib.Path(__file__).resolve().parents[1]
host = root / 'build/PythonHost'
with tempfile.TemporaryDirectory() as folder:
    job = pathlib.Path(folder)
    source = job / 'fixture.py'
    source.write_text('''
import sys
sys.path.append('..')
from base.spider import BaseSpider, Spider
assert BaseSpider is Spider
from Crypto.Cipher import AES
from pyquery import PyQuery
from bs4 import BeautifulSoup

class Spider(Spider):
    def init(self, extend=''):
        self.ext = extend
        self.setCache('runs', int(self.getCache('runs') or 0) + 1)
    def homeContent(self, filter):
        title = PyQuery('<b>title</b>')('b').text()
        return {'class': [{'type_id': self.getCache('runs'), 'type_name': title}], 'list': []}
    def homeVideoContent(self):
        return {'list': [{'vod_id': 'recommended', 'vod_name': self.ext}]}
    def categoryContent(self, tid, pg, filter, extend):
        if tid == 'scores': return {'list': [{'vod_id': 's', 'vod_score': float('nan'), 'vod_remarks': float('inf'),
                                              'nested': [float('-inf'), 8.5]}]}
        if extend: return {'list': [{'vod_id': tid + '-' + pg, 'vod_name': ','.join(k + '=' + v for k, v in sorted(extend.items()))}]}
        return {'list': [{'vod_id': tid + '-' + pg}], 'pagecount': 3}
    def detailContent(self, ids):
        self.selected = ids[0]
        return {'list': [{'vod_id': ids[0], 'vod_name': self.html('<p>x</p>').xpath('//p/text()')[0]}]}
    def searchContent(self, key, quick):
        soup = BeautifulSoup('<a href="/one">One</a>', 'html.parser')
        return {'list': [{'vod_id': soup.a['href'], 'vod_name': key + str(AES.block_size)}]}
    def playerContent(self, flag, id, vipFlags):
        return {'parse': 0, 'url': self.getProxyUrl() + '&id=' + self.selected + '&flag=' + flag}
    def localProxy(self, param):
        self.proxied = getattr(self, 'proxied', 0) + 1
        if param.get('kind') == 'count':
            return [200, 'text/plain', str(self.proxied)]
        return [200, 'application/vnd.apple.mpegurl', '#EXTM3U\\n# ' + param['id'] + ' ' + param['flag']]
''')
    request = job / 'request.json'
    request.write_text(json.dumps(dict(script=str(source), cache=str(job), api='https://fixture.example/spider.py?extend=from-url', key='fixture')))

    def wait(file):
        until = time.monotonic() + 15
        while time.monotonic() < until:
            if file.exists(): return json.loads(file.read_text())
            time.sleep(.02)
        raise AssertionError('Host timed out: ' + str(file) + '\n' + (job / 'log').read_text())

    for run in (1, 2):
        (job / 'ready.json').unlink(missing_ok=True)
        with open(job / 'log', 'w') as log:
            started = time.monotonic()
            process = subprocess.Popen([str(host / 'python/bin/python3'), '-I', '-B', '-u', str(host / 'host.py'), '--serve', str(request)],
                                       stdin=subprocess.PIPE, stdout=log, stderr=log, text=True)
            try:
                assert wait(job / 'ready.json') == {'ready': True}
                startup = time.monotonic() - started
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
                assert home['class'][0] == {'type_id': str(run), 'type_name': 'title'}, home
                assert home['list'] == [{'vod_id': 'recommended', 'vod_name': 'from-url'}], home
                assert call({'t': 'movie', 'pg': '2'})['list'] == [{'vod_id': 'movie-2'}]
                # NaN/Infinity from a spider become null, not invalid JSON that kills the whole answer.
                assert call({'t': 'scores', 'pg': '1'})['list'] == [{'vod_id': 's', 'vod_score': None,
                                                                     'vod_remarks': None, 'nested': [None, 8.5]}]
                filtered = call({'t': 'movie', 'pg': '1', 'filters': json.dumps({'area': '美国', 'year': '2024'})})
                assert filtered['list'] == [{'vod_id': 'movie-1', 'vod_name': 'area=美国,year=2024'}], filtered
                assert call({'ids': 'chosen'})['list'] == [{'vod_id': 'chosen', 'vod_name': 'x'}]
                assert call({'wd': 'key', 'pg': '1'})['list'] == [{'vod_id': '/one', 'vod_name': 'key16'}]
                url = call({'play': 'opaque', 'flag': 'line'})['url']
                assert '/py-proxy?do=py' in url and url.startswith('http://127.0.0.1:'), url
                with urllib.request.urlopen(url, timeout=5) as response:
                    assert response.headers['Content-Type'] == 'application/vnd.apple.mpegurl'
                    assert response.read().decode() == '#EXTM3U\n# chosen line'
                assert (job / 'proxy-active').exists()
                # Ranges use the served manifest bytes, but every manifest request is fresh for live playlists.
                ranged = urllib.request.Request(url, headers={'Range': 'bytes=0-1'})
                with urllib.request.urlopen(ranged, timeout=5) as response:
                    assert response.status == 206 and response.headers['Content-Range'] == 'bytes 0-1/21', response.headers
                    assert response.read() == b'#E'
                with urllib.request.urlopen(urllib.request.Request(url, headers={'Range': 'bytes=-5'}), timeout=5) as response:
                    assert response.status == 206 and response.read() == b' line'
                try:
                    urllib.request.urlopen(urllib.request.Request(url, headers={'Range': 'bytes=99-'}), timeout=5)
                    raise AssertionError('unsatisfiable range accepted')
                except urllib.error.HTTPError as error:
                    assert error.code == 416 and error.headers['Content-Range'] == 'bytes */21'
                counter_url = url.split('&')[0] + '&kind=count'
                with urllib.request.urlopen(counter_url, timeout=5) as response:
                    proxied = int(response.read())
                assert proxied == 5, f'spider localProxy ran {proxied} times; manifest requests must refresh'
                process.stdin.close()
                assert process.wait(timeout=5) == 0
            finally:
                if process.poll() is None: process.kill(); process.wait()
        print(f'run {run}: ready in {startup:.2f}s')

    # FongMi's newer spiders: self.net / self.local / siteKey before init, proxyUrl(params) answered by proxy(params).
    # The site's cookies (`cookie: True`) and local values outlive the process, as in FongMi's app.
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    class Origin(BaseHTTPRequestHandler):
        def log_message(self, *_): pass

        def do_GET(self):
            extra = [('Set-Cookie', 'auth=ok; Path=/; Max-Age=3600')] if self.path == '/login' else []
            self.reply({'path': self.path, 'cookie': self.headers.get('Cookie')}, extra)

        def do_POST(self):
            body = self.rfile.read(int(self.headers.get('Content-Length') or 0)).decode()
            self.reply({'body': body, 'type': self.headers.get('Content-Type')})

        def reply(self, value, extra=()):
            data = json.dumps(value).encode()
            self.send_response(200)
            for key, item in extra: self.send_header(key, item)
            self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(data)))
            self.end_headers(); self.wfile.write(data)

    origin_server = ThreadingHTTPServer(('127.0.0.1', 0), Origin)
    threading.Thread(target=origin_server.serve_forever, daemon=True).start()
    origin = 'http://127.0.0.1:%d' % origin_server.server_address[1]
    modern = job / 'modern'
    modern.mkdir()
    (modern / 'modern.py').write_text('''
import json
from base.spider import Spider as BaseSpider
class Spider(BaseSpider):
    def init(self, extend=""):
        self.origin = json.loads(extend)["origin"]
        self.runs = self.local.get("runs", 0) + 1
        self.local.set("runs", self.runs)
        if self.runs == 1:
            self.net.req(self.origin + "/login", {"cookie": True})
    def homeContent(self, filter):
        seen = self.net.json(self.origin + "/api", {"params": {"q": ["a", "b"], "skip": None}, "cookie": True})
        return {"class": [{"type_id": str(self.runs), "type_name": seen["cookie"] or ""}], "path": seen["path"], "key": self.siteKey}
    def categoryContent(self, tid, pg, filter, extend):
        sent = self.net.json(self.origin + "/form", {"method": "POST", "postType": "form", "data": {"tid": tid, "pg": pg}})
        return {"list": [{"vod_id": sent["body"], "vod_name": sent["type"]}]}
    def detailContent(self, ids):
        answers = self.net.batch([{"url": self.origin + "/api?id=" + i} for i in ids], 2)
        names = self.net.map(answers, lambda answer, index: str(index) + json.loads(answer["content"])["path"], 2)
        return {"list": [{"vod_id": i, "vod_name": n} for i, n in zip(ids, names)]}
    def playerContent(self, flag, id, vipFlags):
        return {"parse": 0, "url": self.proxyUrl({"id": id, "flags": json.dumps(vipFlags)})}
    def proxy(self, params):
        return [200, "application/octet-stream", bytes([0, 128, 255]) + json.dumps(params, sort_keys=True).encode(), {"X-Id": params["id"]}]
''')
    (modern / 'request.json').write_text(json.dumps(dict(script=str(modern / 'modern.py'), cache=str(modern), api='https://fixture.example/modern.py',
                                                         key='modern-site', ext=json.dumps({'origin': origin}))))
    for run in (1, 2):
        with open(modern / 'log', 'w') as log:
            process = subprocess.Popen([str(host / 'python/bin/python3'), '-I', '-B', '-u', str(host / 'host.py'), '--serve', str(modern / 'request.json')],
                                       stdin=subprocess.PIPE, stdout=log, stderr=log, text=True)
            try:
                (modern / 'ready.json').unlink(missing_ok=True)
                assert wait(modern / 'ready.json') == {'ready': True}, (modern / 'log').read_text()

                def ask(ident, params):
                    process.stdin.write(json.dumps(dict(id=f'm{run}-{ident}', params=params)) + '\n'); process.stdin.flush()
                    result = wait(modern / 'responses' / f'm{run}-{ident}.json')
                    assert 'error' not in result, (result, (modern / 'log').read_text())
                    return json.loads(result['result'])
                home = ask('home', {})
                assert home['class'] == [{'type_id': str(run), 'type_name': 'auth=ok'}], home  # run 2: the saved cookie
                assert (home['path'], home['key']) == ('/api?q=a&q=b', 'modern-site'), home
                assert ask('category', {'t': '5', 'pg': '2'})['list'] == [{'vod_id': 'tid=5&pg=2', 'vod_name': 'application/x-www-form-urlencoded'}]
                assert ask('detail', {'ids': 'v1'})['list'] == [{'vod_id': 'v1', 'vod_name': '0/api?id=v1'}]
                url = ask('play', {'flag': 'a', 'play': 'v1'})['url']
                assert '/py-proxy?do=py&siteKey=modern-site&id=v1&flags=' in url, url
                with urllib.request.urlopen(url, timeout=5) as response:
                    body = response.read()
                    assert response.headers['X-Id'] == 'v1' and body[:3] == bytes([0, 128, 255]), (response.headers, body)
                assert json.loads(body[3:]) == {'do': 'py', 'siteKey': 'modern-site', 'id': 'v1', 'flags': '[]'}, body
                process.stdin.close()
                assert process.wait(timeout=5) == 0
            finally:
                if process.poll() is None: process.kill(); process.wait()
    origin_server.shutdown(); origin_server.server_close()
    print('new-style spider ok')

    # iOS and tvOS import the host into one interpreter and call handle() for every source: each source
    # keeps its own spider, cache and proxy, and sources answer side by side.
    embedded = r'''
import json, sys, threading
sys.path.insert(0, sys.argv[1])
import host
job, source = sys.argv[2], sys.argv[3]

def ask(name, params):
    request = dict(session=name, script=source, cache=job + '/' + name, profile=job + '/' + name + '/profile',
                   api='https://fixture.example/spider.py', key=name, ext='ext-' + name, params=params)
    return json.loads(host.handle(json.dumps(request)))

answers = {}
threads = [threading.Thread(target=lambda name=name: answers.__setitem__(name, ask(name, {}))) for name in ('a', 'b')]
for thread in threads: thread.start()
for thread in threads: thread.join()
for name in ('a', 'b'):
    home = json.loads(answers[name]['result'])
    assert home['class'][0]['type_id'] == '1' and home['list'][0]['vod_name'] == 'ext-' + name, answers[name]
assert json.loads(ask('a', {})['result'])['class'][0]['type_id'] == '1', 'the spider was opened twice'
assert json.loads(ask('b', {'wd': 'k'})['result'])['list'][0]['vod_name'] == 'k16'
broken = json.loads(host.handle(json.dumps(dict(session='c', script=job + '/missing.py', cache=job + '/c', api='x', key='c', params={}))))
assert broken.get('errorCode') == 'script_error', broken
# A spider that calls sys.exit() answers with an error; the interpreter is the app's, and must keep running.
exits = job + '/exits.py'
with open(exits, 'w') as stream:
    stream.write('import sys\nfrom base.spider import Spider\nclass Spider(Spider):\n    def searchContent(self, key, quick):\n        sys.exit(3)\n')
exited = json.loads(host.handle(json.dumps(dict(session='d', script=exits, cache=job + '/d', api='x', key='d', params={'wd': 'k'}))))
assert exited.get('errorCode') == 'script_error' and 'SystemExit' in exited['error'], exited
# Recommendations that fail leave the categories; with nothing else to show, the reason is the answer.
for name, classes in (('g', [{'type_id': '1'}]), ('h', [])):
    recommends = job + '/recommends-' + name + '.py'
    with open(recommends, 'w') as stream:
        stream.write('from base.spider import Spider\nclass Spider(Spider):\n    def homeContent(self, filter):\n        return {"class": ' + repr(classes) + '}\n    def homeVideoContent(self):\n        raise RuntimeError("page is down")\n')
    home = json.loads(host.handle(json.dumps(dict(session=name, script=recommends, cache=job + '/' + name, api='x', key=name, params={}))))
    if classes: assert json.loads(home['result'])['class'] == classes, home
    else: assert 'page is down' in home['error'], home
# A comic spider whose homeContent fetched its own list and came back empty (its site could not
# be reached, fetched with urllib and swallowed) is not asked for homeVideoContent as well, and
# its empty answer carries the site's failure beside the categories.
comic = job + '/comic-empty.py'
with open(comic, 'w') as stream:
    stream.write("""
import urllib.request
from base.spider import Spider
class Spider(Spider):
    def homeContent(self, filter):
        try:
            self.calls = getattr(self, 'calls', 0) + 1
            if self.calls == 1:
                urllib.request.urlopen('http://127.0.0.1:9/newmanga?secret=hidden', timeout=2)
        except Exception:
            pass
        return {'class': [{'type_id': '1', 'type_name': 'all'}], 'list': []}
    def homeVideoContent(self):
        return {'list': [{'vod_id': str(self.calls)}]}
""")
request = dict(session='comic-empty', kind='comic', script=comic, cache=job + '/comic-empty', api='x', key='comic-empty', params={})
def read_home(request):
    return json.loads(json.loads(host.handle(json.dumps(request)))['result'])
reply = json.loads(host.handle(json.dumps(request)))
result = json.loads(reply['result'])
assert result['class'] and not result['list'] and 'msg' not in result, result
assert reply['comicFailure']['errorCode'] == 'source_network' and reply['comicFailure']['host'] == '127.0.0.1', reply
assert read_home(request)['list'] == [{'vod_id': '2'}]
video = read_home(dict(request, kind='video', session='comic-control', cache=job + '/ordinary'))
assert video['list'] == [{'vod_id': '1'}] and 'msg' not in video, video
assert host.restart('comic')  # Release both fixtures before the session-limit and trim checks.
# Some scripts declare a bare `class Spider:` without the base class; the base's defaults fill the gaps.
plain = job + '/plain.py'
with open(plain, 'w') as stream:
    stream.write('class Spider:\n    def init(self, extend):\n        self.ext = extend\n    def homeContent(self, filter):\n        return {"class": [{"type_id": self.ext}]}\n')
bare = json.loads(host.handle(json.dumps(dict(session='e', script=plain, cache=job + '/e', api='x', key='e', ext='plain', params={}))))
assert json.loads(bare['result'])['class'][0]['type_id'] == 'plain', bare
assert host.handle('{"command":"cancel","request":"r"}') == '{}'
# A script that keeps a local server of its own goes on naming it after the system took its socket (closed here, as
# iOS and tvOS do to a suspended app). `restart` closes the spider; its next request runs the script again, which
# listens again (issue #5538). Another source's profile restarts nothing.
import urllib.request
owner = job + '/owner.py'
with open(owner, 'w') as stream:
    stream.write("""
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from base.spider import Spider
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.send_header('Content-Length', '2'); self.end_headers(); self.wfile.write(b'ok')
    def log_message(self, *args): pass
server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
class Spider(Spider):
    def playerContent(self, flag, id, vipFlags):
        if id == 'drop': server.socket.close()
        return {'parse': 0, 'url': 'http://127.0.0.1:%d/v.mp4' % server.server_address[1]}
""")
def play(id):
    request = dict(session='own-1', script=owner, cache=job + '/own', api='x', key='own', params={'play': id, 'flag': 'f'})
    return json.loads(json.loads(host.handle(json.dumps(request)))['result'])['url']
def answers(url):
    try:
        with urllib.request.urlopen(url, timeout=5) as response: return response.read() == b'ok'
    except OSError: return False
first = play('v')
assert answers(first), first
assert play('drop') == first and not answers(first), 'the dropped server still answers'
assert play('v') == first, 'the spider names its dead server until it is restarted'
assert json.loads(host.handle('{"command":"restart","profile":"other"}')) == {'result': False}
assert play('v') == first
assert json.loads(host.handle('{"command":"restart","profile":"own"}')) == {'result': True}
fresh = play('v')
assert fresh != first and answers(fresh), (first, fresh)
assert json.loads(host.handle('{"command":"restart"}')) == {'result': False}
# The app has left the screen (BackgroundMemory): `trim` closes every idle source, but not one whose proxy served a
# player in the last five minutes; each one's next request opens it again, its profile kept.
open(job + '/b/proxy-active', 'w').close()
assert json.loads(host.handle('{"command":"trim"}'))['result'] >= 5
assert list(host._slots) == ['b'], list(host._slots)
assert json.loads(ask('a', {})['result'])['class'][0]['type_id'] == '2', 'the closed spider did not open again'
assert json.loads(host.handle('{"command":"trim"}')) == {'result': 1}
# Behind a Settings > Wi-Fi proxy, the app passes it with each request: spiders' requests go through it, except
# loopback, LAN, its exceptions and a spider's own proxy. A request without one goes direct again.
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
seen = []
class Proxy(BaseHTTPRequestHandler):
    def do_GET(self):
        seen.append(self.path)
        self.send_response(200); self.send_header('Content-Length', '9'); self.end_headers(); self.wfile.write(b'via-proxy')
    def log_message(self, *args): pass
server = ThreadingHTTPServer(('127.0.0.1', 0), Proxy)
threading.Thread(target=server.serve_forever, daemon=True).start()
fetches = job + '/fetches.py'
with open(fetches, 'w') as stream:
    stream.write('from base.spider import Spider\nclass Spider(Spider):\n    def homeContent(self, filter):\n        return {"class": [{"type_id": self.fetch("http://proxied.example/a").text}]}\n')
proxy = dict(host='127.0.0.1', port=server.server_address[1], exceptions=['*.direct.example'])
via = json.loads(host.handle(json.dumps(dict(session='f', script=fetches, cache=job + '/f', api='x', key='f', params={}, proxy=proxy))))
assert json.loads(via['result'])['class'][0]['type_id'] == 'via-proxy' and seen == ['http://proxied.example/a'], (via, seen)
address = 'http://127.0.0.1:%d' % proxy['port']
assert host.with_system_proxy('https://site.example/', None) == {'https': address}
assert host.with_system_proxy('http://192.168.1.2/x', None) is None and host.with_system_proxy('http://localhost:9/x', {}) == {}
assert host.with_system_proxy('https://a.direct.example/', None) is None
assert host.with_system_proxy('https://site.example/', {'https': 'http://own:1'}) == {'https': 'http://own:1'}
host.handle(json.dumps(dict(session='e', script=plain, cache=job + '/e', api='x', key='e', ext='plain', params={})))
assert host.system_proxy is None and host.with_system_proxy('https://site.example/', None) is None
server.shutdown()
for name, success in (('success', True), ('failed', False)):
    path = job + '/' + name + '.py'
    with open(path, 'w') as stream:
        stream.write(f"""
from base.spider import Spider
class Spider(Spider):
    def homeContent(self, filter):
        return {{'class': [{{'type_id': '1'}}], 'list': [], 'success': {success}, 'msg': '{name}'}}
    def homeVideoContent(self):
        return {{'list': [{{'vod_id': '1'}}]}}
""")
    result = read_home(dict(request, script=path, session=name, key=name, cache=job + '/' + name))
    if success: assert result['list'] and 'msg' not in result, result
    else: assert not result['list'] and result['msg'] == name, result
# getCache/setCache/delCache from a spider's own thread pool: no writer's key is lost to another's.
concurrent = job + '/concurrent.py'
with open(concurrent, 'w') as stream:
    stream.write("""
from concurrent.futures import ThreadPoolExecutor
from base.spider import Spider
class Spider(Spider):
    def homeContent(self, filter):
        with ThreadPoolExecutor(16) as pool:
            list(pool.map(lambda i: self.setCache('k%d' % i, i), range(64)))
            kept = sum(self.getCache('k%d' % i) is not None for i in range(64))
            list(pool.map(lambda i: self.delCache('k%d' % i), range(0, 64, 2)))
            left = sum(self.getCache('k%d' % i) is not None for i in range(64))
        return {'class': [{'type_id': '%d/%d' % (kept, left)}], 'list': []}
""")
result = read_home(dict(request, script=concurrent, session='concurrent', key='concurrent', cache=job + '/concurrent'))
assert result['class'][0]['type_id'] == '64/32', result
print('embedded ok')
'''
    done = subprocess.run([str(host / 'python/bin/python3'), '-I', '-B', '-c', embedded, str(host), str(job / 'embedded'), str(source)],
                          capture_output=True, text=True, timeout=60)
    assert done.returncode == 0 and done.stdout.strip().endswith('embedded ok'), done.stdout + done.stderr
print('Python host checks passed: base.spider, bundled libraries, persistent cache, search arity, proxy with byte ranges, response protocol, '
      'FongMi net/local/proxy(params) with saved cookies, embedded sessions, restart of a source with its own server.')
