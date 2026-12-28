#!/usr/bin/env python3
"""Controls the app Yingxia on another device, over the Wi-Fi both are on, Tailscale or an iPhone's cable. Needs only Python 3.
  python3 yingxia.py                             the tools and what they take
  python3 yingxia.py call TOOL ['{json}'|@file]  runs one and prints its answer
  python3 yingxia.py stdio                       an MCP server on standard input and output, for MCP clients"""
import hashlib, hmac, http.client, json, os, plistlib, socket, struct, sys, threading
KEY, HOSTS = os.environ.get("YINGXIA_KEY", "{{key}}"), os.environ.get("YINGXIA_HOSTS", "{{hosts}}").split()
CABLE, PORT = os.environ.get("YINGXIA_CABLE", "{{cable}}") == "yes", int(os.environ.get("YINGXIA_PORT", "8795"))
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
def connect():
    for host in list(HOSTS):
        try: s = socket.create_connection((host, PORT), 4)
        except OSError: continue
        HOSTS.remove(host); HOSTS.insert(0, host); s.settimeout(300); return s
    s = wired() if CABLE else None
    if s: s.settimeout(300); return s
    raise Trouble("Yingxia doesn't answer. It has to be open, with Assistant > Connect Agents turned on (on an iPhone or iPad, leave that page open before going to another app), and on the same Wi-Fi or Tailscale network as this computer. If its network has changed since, copy the prompt again. If macOS asks whether this app may find devices on the local network, allow it (System Settings > Privacy & Security > Local Network). Some guest and office networks keep devices apart: then use Tailscale on both" + (", or plug in the cable and tap Trust." if CABLE else "."))
def mark(words): return hmac.new(KEY.encode(), words.encode(), "sha256").hexdigest()
def send(body, headers={}):  # the key is never sent: it signs a word from the app and the message, and the app signs its answer
    link = http.client.HTTPConnection("127.0.0.1"); link.auto_open = 0; link.sock = connect()
    try:
        link.request("POST", "/mcp", b"", {"Authorization": "Signed"}); reply = link.getresponse(); reply.read()
        kind, _, word = (reply.getheader("WWW-Authenticate") or "").partition(" ")
        if kind != "Signed" or not word: raise Trouble("What answers there isn't Yingxia. Copy the prompt from the app again.")
        total = hashlib.sha256(body).hexdigest()
        link.request("POST", "/mcp", body, dict(headers, **{"Authorization": "Signed %s.%s.%s" % (word, total, mark("ask %s %s" % (word, total))), "Content-Type": "application/json", "Connection": "close"}))
        reply = link.getresponse(); back = reply.read()
    except (OSError, http.client.HTTPException): raise Trouble("The connection was lost. Yingxia has to stay open. Check with app_state how things stand before trying again.")
    finally: link.close()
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
