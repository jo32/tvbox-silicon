#!/usr/bin/env python3
"""Controls the app Yingxia on another device, over the Wi-Fi both are on, an iPhone's cable or the internet. Needs only Python 3.
  python3 yingxia.py                             the tools and what they take
  python3 yingxia.py call TOOL ['{json}'|@file]  runs one and prints its answer
  python3 yingxia.py stdio                       an MCP server on standard input and output, for MCP clients"""
import base64, hashlib, hmac, http.client, json, os, plistlib, socket, ssl, struct, sys, threading, urllib.parse, urllib.request
KEY, HOSTS = os.environ.get("YINGXIA_KEY", "{{key}}"), os.environ.get("YINGXIA_HOSTS", "{{hosts}}").split()
CABLE, PORT = os.environ.get("YINGXIA_CABLE", "{{cable}}") == "yes", int(os.environ.get("YINGXIA_PORT", "8795"))
LAST = [""]
class Trouble(Exception): pass

def mux():  # the system's own service for iPhones on a cable (usbmuxd)
    if os.name == "nt": return socket.create_connection(("127.0.0.1", 27015), 5)
    s = socket.socket(socket.AF_UNIX); s.settimeout(5); s.connect("/var/run/usbmuxd"); return s
def take(s, n):
    data = b""
    while len(data) < n:
        more = s.recv(n - len(data))
        if not more: raise OSError("closed")
        data += more
    return data
def ask(s, **message):
    body = plistlib.dumps(dict(message, ClientVersionString="yingxia", ProgName="yingxia"))
    s.sendall(struct.pack("<4I", 16 + len(body), 1, 8, 1) + body)
    return plistlib.loads(take(s, struct.unpack("<4I", take(s, 16))[0] - 16))
def wired():
    try:
        s = mux(); phones = ask(s, MessageType="ListDevices").get("DeviceList", []); s.close()
        for phone in [p for p in phones if p["Properties"].get("ConnectionType") == "USB"]:
            s = mux()
            if ask(s, MessageType="Connect", DeviceID=phone["DeviceID"], PortNumber=socket.htons(PORT)).get("Number") == 0: return s
            s.close()
    except (OSError, AttributeError): pass
def proxy_for(scheme, host):  # honors https_proxy / http_proxy / no_proxy environment variables
    if not host or urllib.request.proxy_bypass(host): return None
    raw = urllib.request.getproxies().get(scheme) or urllib.request.getproxies().get("all")
    link = urllib.parse.urlsplit(raw if "://" in raw else "http://" + raw) if raw else None
    return link if link and link.scheme in ("http", "https") else None  # not a SOCKS one: straight on, as without a proxy
def far(url):  # through Cloudflare or Yingxia's server, which passes messages on to the app
    link = urllib.parse.urlsplit(url); secure = link.scheme == "https"; port = link.port or (443 if secure else 80)
    proxy = proxy_for(link.scheme, link.hostname)
    if proxy and proxy.hostname:
        s = socket.create_connection((proxy.hostname, proxy.port or (443 if proxy.scheme == "https" else 80)), 10)
        if proxy.scheme == "https": s = ssl.create_default_context().wrap_socket(s, server_hostname=proxy.hostname)
        target = "[%s]:%d" % (link.hostname, port) if ":" in link.hostname else "%s:%d" % (link.hostname, port)
        head = "CONNECT %s HTTP/1.1\r\nHost: %s\r\n" % (target, target)
        if proxy.username is not None:
            cred = "%s:%s" % (urllib.parse.unquote(proxy.username), urllib.parse.unquote(proxy.password or ""))
            head += "Proxy-Authorization: Basic %s\r\n" % base64.b64encode(cred.encode()).decode()
        s.sendall((head + "\r\n").encode())
        reply = b""
        while b"\r\n\r\n" not in reply:
            chunk = s.recv(4096)
            if not chunk: s.close(); raise OSError("proxy closed")
            reply += chunk
        status = reply.split(b"\r\n", 1)[0].split(b" ", 2)
        if len(status) < 2 or not status[1].startswith(b"2"):
            s.close(); raise OSError("proxy %s" % reply.split(b"\r\n", 1)[0].decode("latin-1", "replace"))
    else:
        s = socket.create_connection((link.hostname, port), 10)
    return ssl.create_default_context().wrap_socket(s, server_hostname=link.hostname) if secure else s
def doors():  # the ways to the app, the last one that worked first: how to open it, its name and the path there
    near, away = [h for h in HOSTS if "://" not in h], [h for h in HOSTS if "://" in h]; wait = 2 if away else 4
    ways = [(h, lambda h=h: socket.create_connection((h, PORT), wait), "127.0.0.1", "/mcp") for h in near]
    if CABLE: ways.append(("cable", wired, "127.0.0.1", "/mcp"))
    ways += [(h, lambda h=h: far(h), urllib.parse.urlsplit(h).netloc, urllib.parse.urlsplit(h).path) for h in away]
    return sorted(ways, key=lambda way: way[0] != LAST[0])
def enter():  # a connection to the app, and its word to sign
    why = ""
    for name, open_it, host, path in doors():
        link = http.client.HTTPConnection(host); link.auto_open = 0
        try:
            link.sock = open_it()
            if not link.sock: continue
            link.sock.settimeout(20); link.request("POST", path, b"", {"Authorization": "Signed", "User-Agent": "yingxia-agent"}); reply = link.getresponse(); said = reply.read()
            kind, _, word = (reply.getheader("WWW-Authenticate") or "").partition(" ")
            if kind == "Signed" and word: link.sock.settimeout(300); LAST[0] = name; return link, path, word
            why = json.loads(said)["error"]["message"] if "://" in name and said.startswith(b"{") else "What answers at %s isn't Yingxia." % name
        except (OSError, http.client.HTTPException, ValueError, KeyError) as error: why = "%s: %s" % (name, error)
        link.close()
    raise Trouble("Yingxia doesn't answer. It has to be open, with Assistant > Connect Agents turned on (on an iPhone or iPad, leave that page open before going to another app). On another network than this computer it also needs Connect from Anywhere on that page, connected. If the network, the key or the internet address has changed since, or Connect from Anywhere was turned on later, copy the prompt again. If macOS asks whether this app may find devices on the local network, allow it." + (" (%s)" % why if why else ""))
def mark(words): return hmac.new(KEY.encode(), words.encode(), "sha256").hexdigest()
def send(body, headers={}):  # the key is never sent: it signs a word from the app and the message, and the app signs its answer
    link, path, word = enter()
    try:
        total = hashlib.sha256(body).hexdigest()
        link.request("POST", path, body, dict(headers, **{"User-Agent": "yingxia-agent", "Authorization": "Signed %s.%s.%s" % (word, total, mark("ask %s %s" % (word, total))), "Content-Type": "application/json"}))
        reply = link.getresponse(); back = reply.read()
    except (OSError, http.client.HTTPException): raise Trouble("The connection was lost. Yingxia has to stay open. Check with app_state how things stand before trying again.")
    finally: link.close()
    if reply.status in (413, 429, 502, 503, 504) and not reply.getheader("X-Signed"): raise Trouble(json.loads(back)["error"]["message"] if back.startswith(b"{") else "Yingxia's server answered %s." % reply.status)
    if reply.status == 401: raise Trouble("The key is no longer right. Copy the prompt from the app again.")
    if not hmac.compare_digest(reply.getheader("X-Signed") or "", mark("reply %s %s" % (word, hashlib.sha256(back).hexdigest()))): raise Trouble("The answer didn't come from this Yingxia, so it was thrown away. Copy the prompt from the app again.")
    return back
def rpc(method, **params):
    answer = json.loads(send(json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()))
    if "error" in answer: raise Trouble(answer["error"]["message"])
    return answer["result"]

def stdio():
    lock, open_calls = threading.Lock(), []
    def one(line):
        try: message = json.loads(line)
        except ValueError: return
        params = message.get("params") or {}; version = (params.get("_meta") or {}).get("io.modelcontextprotocol/protocolVersion")
        headers = {"MCP-Protocol-Version": version, "Mcp-Method": message.get("method", "")} if version else {}
        if version and params.get("name"): headers["Mcp-Name"] = params["name"]
        try: back = send(line.encode(), headers)
        except Trouble as why: back = json.dumps({"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32000, "message": str(why)}}).encode() if message.get("id") is not None else b""
        if back:
            with lock: print(back.decode(), flush=True)
    for line in sys.stdin:
        if line.strip(): call = threading.Thread(target=one, args=(line.strip(),)); call.start(); open_calls.append(call)
    for call in open_calls: call.join()

def main():
    what, rest = (sys.argv[1:2] or ["tools"])[0], sys.argv[2:]
    if what == "stdio": return stdio()
    if what == "call" and rest:
        given = rest[1] if len(rest) > 1 else "{}"
        if given.startswith("@"):
            with open(given[1:], encoding="utf-8") as file: given = file.read()
        try: given = json.loads(given)
        except ValueError as why: raise Trouble("The arguments aren't JSON: %s" % why)
        result = rpc("tools/call", name=rest[0], arguments=given)
        print("\n".join(part.get("text", "") for part in result["content"])); sys.exit(1 if result.get("isError") else 0)
    if what != "tools": sys.exit(__doc__)
    print(__doc__, "\n")
    for tool in rpc("tools/list")["tools"]: print("%s: %s\n  %s\n" % (tool["name"], tool["description"], json.dumps(tool["inputSchema"].get("properties", {}), ensure_ascii=False)))

if __name__ == "__main__":
    for stream in (sys.stdin, sys.stdout, sys.stderr): stream.reconfigure(encoding="utf-8")
    try: main()
    except Trouble as why: sys.exit(str(why))
