# Feed scripts (JavaScript or Python)

A feed script gives the RSS section articles from a site that has no RSS feed. It is a normal TVBox spider with one
difference: it returns articles instead of videos. It runs wherever the app runs JavaScript or Python sources (Mac,
iPhone, iPad, Apple TV).

## Add one

Paste the script's address in **Add a Source**, or choose the file there. It then appears in **RSS** beside the other
feeds and refreshes with them.

## Write one

1. Mark it. Put a comment line that says only `@feed` near the top (in the first 8 KB): `# @feed` in Python,
   `// @feed` in JavaScript. Without the mark, the app takes the script for a video source.
2. Return a [JSON Feed](https://www.jsonfeed.org/version/1.1/) from `homeContent` (Python) or `home` (JavaScript).
3. Optional: return an article's text from `detailContent` (Python) or `detail` (JavaScript). The app asks for it when
   an article without text is opened, and keeps it.

### Fields

| Where | Field | Meaning |
| --- | --- | --- |
| Feed | `title` | The feed's name |
| Feed | `items` | The articles (required; may be empty) |
| Feed | `home_page_url`, `description`, `icon` | Optional. Relative addresses resolve against `home_page_url` |
| Article | `id` | Its own key; also what `detail` receives. Without one, its `url` is used, then its `title` |
| Article | `title`, `url`, `summary`, `image` | Optional |
| Article | `content_html` or `content_text` | The text, when the list already has it |
| Article | `date_published`, `date_modified` | `2026-12-22T08:00:00Z`, or a Unix time |
| Article | `authors` | `[{ "name": "…" }]` |

The app keeps the newest 200 articles of a feed. The reader shows text only for now: pictures inside an article are
left out.

### Python

```python
# @feed
from base.spider import Spider as BaseSpider

HOST = 'https://news.example.com'


class Spider(BaseSpider):
    def init(self, extend=''):
        pass

    def homeContent(self, filter):
        posts = self.fetch(f'{HOST}/api/posts').json()
        return {
            'title': 'Example News',
            'home_page_url': HOST,
            'items': [{'id': str(p['id']), 'title': p['title'], 'url': f"/post/{p['id']}",
                       'summary': p['intro'], 'date_published': p['time']} for p in posts],
        }

    def detailContent(self, ids):
        return {'content_html': self.fetch(f'{HOST}/api/posts/{ids[0]}').json()['body']}
```

### JavaScript

```js
// @feed
const HOST = 'https://news.example.com';
const get = async url => JSON.parse((await req(url)).content);

export default {
    async init(ext) {},
    async home() {
        const posts = await get(`${HOST}/api/posts`);
        return JSON.stringify({
            title: 'Example News',
            home_page_url: HOST,
            items: posts.map(p => ({ id: String(p.id), title: p.title, url: `/post/${p.id}`, summary: p.intro, date_published: p.time })),
        });
    },
    async detail(id) {
        return JSON.stringify({ content_html: (await get(`${HOST}/api/posts/${id}`)).body });
    },
};
```

To report a problem to the reader, return `{"msg": "what went wrong"}` without `items`.

Private scripts (`.yxpy`, `.yxjs`, [PRIVATE_SCRIPTS.md](PRIVATE_SCRIPTS.md)) work too: put the mark in the script before
encrypting it.
