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
4. Optional: categories, filters, more pages and search. They are the same calls and fields a video source uses, with
   `items` in place of `list` (see below).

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

### Categories, filters, pages and search

| Where | Field | Meaning |
| --- | --- | --- |
| `homeContent` / `home` | `class` | The categories: `[{ "type_id": "tech", "type_name": "Tech" }]`. They show as chips after **Latest** |
| `homeContent` / `home` | `filters` | A category's filters by its `type_id`: `{ "tech": [{ "key": "year", "name": "Year", "value": [{ "n": "2026", "v": "2026" }] }] }` |
| Every list | `pagecount` | How many pages the list has. Without it, there is one. Don't know? Give a large number: a page with nothing new ends the list |

| Call | Asked for |
| --- | --- |
| `categoryContent(tid, pg, filter, extend)` / `category(tid, pg, filter, extend)` | Page `pg` of category `tid`, with the chosen filters in `extend` (`{ "year": "2026" }`). An empty `tid` is the feed's own list, from page `"2"` on (`homeContent` / `home` gave page 1) |
| `searchContent(key, quick, pg)` / `search(wd, quick, pg)` | Page `pg` of a search |

- `pg` is text and starts at `"1"`. The next page is asked for when the reader scrolls to the end, so a site can have any
  number of articles.
- Search also finds saved articles. In All Feeds it asks up to 8 scripts at once.
- A script can leave `items` out of `homeContent` / `home` when it has `class`: the first category then opens.
- Older pages, categories and search results are not saved. Their articles open and can be marked read like any other.

The app saves the newest 200 articles of a feed's own list. The reader shows text only for now: pictures inside an article are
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

    # Optional: more pages and categories (homeContent then adds 'class' and 'pagecount')
    def categoryContent(self, tid, pg, filter, extend):
        data = self.fetch(f'{HOST}/api/posts?category={tid}&page={pg}&year={extend.get("year", "")}').json()
        return {'items': [{'id': str(p['id']), 'title': p['title']} for p in data['posts']], 'pagecount': data['pages']}

    # Optional: search
    def searchContent(self, key, quick, pg='1'):
        data = self.fetch(f'{HOST}/api/search', params={'q': key, 'page': pg}).json()
        return {'items': [{'id': str(p['id']), 'title': p['title']} for p in data['posts']], 'pagecount': data['pages']}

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
    // Optional: more pages and categories (home then adds class and pagecount)
    async category(tid, pg, filter, extend) {
        const data = await get(`${HOST}/api/posts?category=${tid}&page=${pg}&year=${extend.year || ''}`);
        return JSON.stringify({ items: data.posts.map(p => ({ id: String(p.id), title: p.title })), pagecount: data.pages });
    },
    // Optional: search
    async search(wd, quick, pg) {
        const data = await get(`${HOST}/api/search?q=${encodeURIComponent(wd)}&page=${pg}`);
        return JSON.stringify({ items: data.posts.map(p => ({ id: String(p.id), title: p.title })), pagecount: data.pages });
    },
    async detail(id) {
        return JSON.stringify({ content_html: (await get(`${HOST}/api/posts/${id}`)).body });
    },
};
```

To report a problem to the reader, return `{"msg": "what went wrong"}` without `items`.

Private scripts (`.yxpy`, `.yxjs`, [PRIVATE_SCRIPTS.md](PRIVATE_SCRIPTS.md)) work too: put the mark in the script before
encrypting it.
