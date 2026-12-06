"""Rebind supported TVBox proxy placeholders without unwrapping the spider's target URL."""
import json
import re
from xml.sax.saxutils import escape

MANIFEST_LIMIT = 2 * 1024 * 1024
_LOOPBACK = re.compile(r'^(?i:http://(?:127\.0\.0\.1|localhost|\[::1\]))(?::(-1|[0-9]{1,5}))?/proxy(?:\?|$)')
_XML_TOKEN = re.compile(r'<!--(?:.*?-->|.*\Z)|<!\[CDATA\[(?:.*?\]\]>|.*\Z)|<\?(?:.*?\?>|.*\Z)|'
                        r'<(?:[^<>"\']|"[^"]*"|\'[^\']*\')*>|[^<]+|<', re.S)
_BASE_URL = re.compile(r'<(?:[\w.-]+:)?BaseURL(?:\s|>)')
_XML_ENTITY = re.compile(r'&(?:amp|lt|gt|quot|apos|#[0-9]+|#x[0-9a-fA-F]+);')
_XML_NAMES = {'&amp;': '&', '&lt;': '<', '&gt;': '>', '&quot;': '"', '&apos;': "'"}


def bind_url(address, proxy_url):
    """Only proxy:// and exact HTTP loopback /proxy placeholders belong to this session.

    Keep the query verbatim, including percent escapes and DASH $Number$ templates: the
    spider still owns authentication, signing and any transformations of the actual target.
    """
    if address.lower().startswith('proxy://'):
        query = address[8:]
        if query.startswith('?'):
            query = query[1:]
    else:
        match = _LOOPBACK.match(address)
        if not match or (match[1] is not None and int(match[1]) > 65535):
            return address
        query = address[match.end():]
    return proxy_url.split('?', 1)[0] + '?' + (query or 'do=py')


def bind_values(value, proxy_url, encoded_depth=0, envelope=True):
    """Walk JSON values, including JSON text in the known playback result envelopes."""
    if isinstance(value, str):
        bound = bind_url(value, proxy_url)
        if bound != value or not envelope or encoded_depth >= 4:
            return bound
        try:
            nested = json.loads(value)
        except (ValueError, TypeError):
            return value
        if isinstance(nested, (dict, list)):
            result = bind_values(nested, proxy_url, encoded_depth + 1)
            if result != nested:
                return json.dumps(result, ensure_ascii=False)
        return value
    if isinstance(value, dict):
        return {key: bind_values(item, proxy_url, encoded_depth, key in ('data', 'result', 'play'))
                for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [bind_values(item, proxy_url, encoded_depth, False) for item in value]
    return value


def manifest_kind(mime, body):
    """Typed streams can be read within a bound; eager bodies can also be recognized by their signature."""
    mime = mime.lower()
    if 'mpegurl' in mime:
        return 'hls'
    if 'dash+xml' in mime:
        return 'dash'
    if isinstance(body, bytes):
        head = body[:1024].lstrip(b'\xef\xbb\xbf \t\r\n')
        if head.startswith(b'#EXTM3U'):
            return 'hls'
        if re.match(rb'(?:<\?xml[^>]*>\s*)?(?:<!--.*?-->\s*)*<(?:[\w.-]+:)?MPD(?:\s|/?>)', head, re.S):
            return 'dash'
    return None


def _xml_value(value):
    # Decode XML's five named entities and numeric references once; never expand a DTD.
    def entity(match):
        token = match[0]
        if token in _XML_NAMES:
            return _XML_NAMES[token]
        try:
            return chr(int(token[3:-1], 16) if token.startswith('&#x') else int(token[2:-1]))
        except (ValueError, OverflowError):
            return token
    return _XML_ENTITY.sub(entity, value)


def bind_manifest(body, kind, proxy_url):
    try:
        text = body.decode('utf-8')
    except UnicodeDecodeError:
        return body
    if kind == 'hls':
        def hls_line(line):
            """Rewrite URI attributes with one quote-aware pass over a tag line."""
            colon = line.find(':')
            if colon < 0:
                return line
            result = []
            i = 0
            quote = None
            field_start = False
            length = len(line)
            while i < length:
                char = line[i]
                if quote is not None:
                    result.append(char)
                    if char == quote:
                        quote = None
                    i += 1
                    continue
                if char in ('"', "'"):
                    quote = char
                    result.append(char)
                    i += 1
                    continue
                if char == ',' or i == colon:
                    field_start = True
                elif not char.isspace():
                    is_uri = field_start and line.startswith('URI', i)
                    field_start = False
                    if not is_uri:
                        result.append(char)
                        i += 1
                        continue
                    j = i + 3
                    while j < length and line[j].isspace():
                        j += 1
                    if j < length and line[j] == '=':
                        j += 1
                        while j < length and line[j].isspace():
                            j += 1
                        if j < length and line[j] in ('"', "'"):
                            delimiter = line[j]
                            value_start = j + 1
                            value_end = value_start
                            while value_end < length and line[value_end] != delimiter:
                                value_end += 1
                            if value_end < length:
                                result.append(line[i:value_start])
                                result.append(bind_url(line[value_start:value_end], proxy_url))
                                result.append(delimiter)
                                i = value_end + 1
                                continue
                result.append(char)
                i += 1
            return ''.join(result)

        lines = []
        for line in text.splitlines(keepends=True):
            if line.lstrip('\ufeff \t').startswith('#'):
                if line.lstrip('\ufeff \t').startswith('#EXT-X-'):
                    line = hls_line(line)
            elif line.strip():
                uri = line.strip()
                line = line.replace(uri, bind_url(uri, proxy_url), 1)
            lines.append(line)
        return ''.join(lines).encode('utf-8')

    def xml_uri(value):
        decoded = _xml_value(value)
        bound = bind_url(decoded, proxy_url)
        return value if bound == decoded else escape(bound, {'"': '&quot;', "'": '&apos;'})

    def xml_attributes(token):
        """Rewrite target XML attributes with one quote-aware pass over a start tag."""
        target = {'initialization', 'media', 'sourceURL', 'index'}
        result = []
        i = 0
        length = len(token)
        while i < length:
            if token[i] in ('"', "'"):
                delimiter = token[i]
                end = i + 1
                while end < length and token[end] != delimiter:
                    end += 1
                end = min(end + 1, length)
                result.append(token[i:end])
                i = end
                continue
            if token[i].isspace():
                start = i
                while i < length and token[i].isspace():
                    i += 1
                whitespace = token[start:i]
                name_start = i
                while i < length and (token[i].isalnum() or token[i] in '._:-'):
                    i += 1
                name = token[name_start:i]
                if name:
                    after_name = i
                    while i < length and token[i].isspace():
                        i += 1
                    if i < length and token[i] == '=':
                        i += 1
                        while i < length and token[i].isspace():
                            i += 1
                        if i < length and token[i] in ('"', "'"):
                            delimiter = token[i]
                            value_start = i + 1
                            value_end = value_start
                            while value_end < length and token[value_end] != delimiter:
                                value_end += 1
                            if value_end < length:
                                if name in target:
                                    result.append(whitespace + token[name_start:value_start])
                                    result.append(xml_uri(token[value_start:value_end]))
                                    result.append(delimiter)
                                else:
                                    result.append(token[start:value_end + 1])
                                i = value_end + 1
                                continue
                    # It was not an attribute; restore the consumed lookahead and continue.
                    result.append(token[start:after_name])
                    i = after_name
                    continue
                result.append(whitespace)
                continue
            result.append(token[i])
            i += 1
        return ''.join(result)

    # Tokenize instead of serializing XML: preserve namespaces, timelines, comments and
    # literal DASH templates. Only URI attribute values and BaseURL text may change.
    in_base_url = False
    parts = []
    for match in _XML_TOKEN.finditer(text):
        token = match[0]
        if in_base_url and token.startswith('<![CDATA['):
            value = token[9:-3].strip()
            if value:
                token = token.replace(value, bind_url(value, proxy_url), 1)
        elif token.startswith(('<!', '<?')):
            pass
        elif token.startswith('<'):
            in_base_url = bool(_BASE_URL.match(token)) and not token.rstrip().endswith('/>')
            if not token.startswith('</'):
                token = xml_attributes(token)
        elif in_base_url:
            value = token.strip()
            if value:
                token = token.replace(value, xml_uri(value), 1)
        parts.append(token)
    return ''.join(parts).encode('utf-8')
