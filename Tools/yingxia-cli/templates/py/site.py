# {{name}}: a TVBox Python spider. Yingxia runs it on CPython with requests, lxml, bs4, pyquery and pycryptodome.
# iPhone, iPad and Apple TV have no `cryptography`/`cffi` and cannot start processes: `yingxia check --device iphone`.
import json
import sys

sys.path.append('..')
from base.spider import Spider as BaseSpider  # noqa: E402

HOST = 'https://example.com'


class Spider(BaseSpider):
    def getName(self):
        return {{nameJSON}}

    def init(self, extend=''):
        pass

    def homeContent(self, filter):
        return {'class': [{'type_id': 'movie', 'type_name': 'Movies'}, {'type_id': 'tv', 'type_name': 'Series'}], 'filters': {}}

    def homeVideoContent(self):
        return {'list': []}

    def categoryContent(self, tid, pg, filter, extend):
        # html = self.fetch(f'{HOST}/list/{tid}/{pg}', headers={'User-Agent': 'Mozilla/5.0'}).text
        items = [{'vod_id': 'demo-1', 'vod_name': 'Big Buck Bunny', 'vod_pic': '', 'vod_remarks': 'Demo'}]
        return {'page': int(pg), 'pagecount': 1, 'limit': len(items), 'total': len(items), 'list': items}

    def detailContent(self, ids):
        return {'list': [{
            'vod_id': ids[0], 'vod_name': 'Big Buck Bunny', 'vod_content': 'A demo entry. Replace it with what the site returns.',
            'vod_play_from': 'Demo',
            'vod_play_url': 'Episode 1$https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8',
        }]}

    def searchContent(self, key, quick, pg='1'):
        return {'list': []}

    def playerContent(self, flag, id, vipFlags):
        return {'parse': 0, 'url': id, 'header': {}}

    def localProxy(self, param):
        return [404, 'text/plain', 'not found']
