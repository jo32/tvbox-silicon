#!/usr/bin/env python3
"""A pretend Cloudflare site for QA of the clearance relay (Sources/TVCore/CloudflareRelay.swift):
qa-cloudflare-mock.py <port> <log>, then open its sources in a Debug build, e.g. on a simulator:
`-qaIsolatedData 1 -qaSection Sources -qaSubscription http://127.0.0.1:<port>/sub.json -qaPage site:cfmock-auto`
(on the Mac also `-subscriptions '<5b5d>'`, or the saved subscriptions' restore makes the QA import wait).

/sub.json      a subscription with two Python sources (auto check, and one that needs a click)
/spider.py     their spider: homeContent fetches /auto or /click with Python requests
/auto, /click  Cloudflare's check (403, cf-mitigated: challenge) until the request carries the cookie the check's
               script sets AND a Safari User-Agent, as cf_clearance is bound to the browser that earned it.
"""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT, LOG = int(sys.argv[1]), sys.argv[2]
ORIGIN = 'http://127.0.0.1:%d' % PORT

SPIDER = '''import re, requests
from base.spider import Spider as Base
ORIGIN = %r
class Spider(Base):
    def init(self, extend=''): self.mode = extend or 'auto'
    def getName(self): return 'cfmock'
    def homeContent(self, filter):
        r = requests.get(ORIGIN + '/' + self.mode, headers={'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120'}, timeout=10)
        m = re.search('<h1>(.*?)</h1>', r.text)
        name = m.group(1) if m else 'BLOCKED HTTP %%d' %% r.status_code
        return {'class': [{'type_id': '1', 'type_name': 'Mock'}],
                'list': [{'vod_id': '1', 'vod_name': name, 'vod_pic': '', 'vod_remarks': 'HTTP %%d' %% r.status_code}]}
''' % ORIGIN

CHECK = '''<!DOCTYPE html><html><head><title>Just a moment...</title>
<meta name="viewport" content="width=device-width"></head><body style="font:20px -apple-system;padding:40px">
<h2>Checking your browser (%s)</h2><div id="challenge-stage"></div>
<script>window._cf_chl_opt = {};
function pass() { document.cookie = 'cf_clearance=ok-%s; path=/; max-age=3600'; location.reload(); }
%s</script></body></html>'''


def log(*values):
    with open(LOG, 'a') as stream:
        stream.write(time.strftime('%H:%M:%S ') + ' '.join(str(value) for value in values) + '\n')


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_): pass

    def reply(self, status, body, mime='text/html; charset=utf-8', headers=()):
        data = body.encode('utf-8')
        self.send_response(status)
        self.send_header('Content-Type', mime)
        for name, value in headers:
            self.send_header(name, value)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.split('?')[0]
        agent, cookie = self.headers.get('User-Agent', ''), self.headers.get('Cookie', '')
        if path == '/sub.json':
            sites = [{'key': 'cfmock-' + mode, 'name': 'CF Mock ' + mode, 'type': 3, 'api': ORIGIN + '/spider.py',
                      'ext': mode, 'searchable': 0} for mode in ('auto', 'click')]
            return self.reply(200, json.dumps({'sites': sites}), 'application/json')
        if path == '/spider.py':
            return self.reply(200, SPIDER, 'text/plain; charset=utf-8')
        if path in ('/auto', '/click'):
            mode = path[1:]
            safari = 'Safari/' in agent and 'Version/' in agent
            passed = ('cf_clearance=ok-' + mode) in cookie
            log(path, 'agent=' + ('safari' if safari else agent[:40]), 'clearance=' + str(passed))
            if passed and safari:
                return self.reply(200, '<html><body><h1>Cleared %s</h1></body></html>' % mode)
            script = 'setTimeout(pass, 800);' if mode == 'auto' else \
                'document.body.insertAdjacentHTML("beforeend", "<button id=v onclick=pass() style=font-size:24px>Verify you are human</button>");'
            return self.reply(403, CHECK % (mode, mode, script),
                              headers=[('Server', 'cloudflare'), ('cf-mitigated', 'challenge')])
        self.reply(404, 'not found', 'text/plain')


ThreadingHTTPServer(('127.0.0.1', PORT), Handler).serve_forever()
