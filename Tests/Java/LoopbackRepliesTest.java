import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.jar.*;
import java.util.zip.*;

/**
 * A plugin's own server that copies "Transfer-Encoding: chunked" from its drive onto a reply it sends plain, which iOS
 * refuses (#9965): the header is left out, and every other reply passes as it was written.
 */
public final class LoopbackRepliesTest {
    static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }

    /** What a plugin's class does: getOutputStream on the socket it accepted. */
    public static final class Server {
        public static OutputStream open(Socket socket) throws IOException { return socket.getOutputStream(); }
    }
    interface Opener { OutputStream open(Socket socket) throws Exception; }
    static Opener opener = tvbox.runtime.LoopbackReplies::outputStream;

    /** What a client reads of `parts`, each written and flushed as NanoHTTPD does; a null part is a flush alone. */
    static String sent(String... parts) throws Exception {
        try (ServerSocket listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress());
             Socket client = new Socket(InetAddress.getLoopbackAddress(), listener.getLocalPort()); Socket accepted = listener.accept()) {
            OutputStream out = opener.open(accepted);
            for (String part : parts) { if (part != null) out.write(part.getBytes(StandardCharsets.ISO_8859_1)); out.flush(); }
            out.close();
            return new String(client.getInputStream().readAllBytes(), StandardCharsets.ISO_8859_1);
        }
    }
    static void same(String name, String... parts) throws Exception {
        StringBuilder all = new StringBuilder();
        for (String part : parts) if (part != null) all.append(part);
        String got = sent(parts);
        check(got.equals(all.toString()), name + " changed: " + got);
    }

    public static void main(String[] arguments) throws Exception {
        String ok = "HTTP/1.1 206 Partial Content \r\nContent-Type: video/x-matroska\r\n", te = "transfer-encoding: chunked\r\n";
        String length = "Content-Length: 6\r\nConnection: keep-alive\r\nContent-Length: 6\r\n\r\n";
        String fixed = ok + length + "\u001aEabcd";
        check(sent(ok + te + length, "\u001aEabcd").equals(fixed), "copied header kept");
        check(sent(ok + te + length, "\u001a", "Eabcd").equals(fixed), "copied header kept, body in pieces");
        // A body that reads as hex digits, whole.
        check(sent(ok + te + length, "abc", "def").equals(ok + length + "abcdef"), "hex body");
        // Two replies on one connection, and one after a plain reply.
        check(sent(ok + te + length, "\u001aEabcd", ok + te + length, "\u001aEabcd").equals(fixed + fixed), "second reply");
        check(sent(ok + length, "\u001aEabcd", ok + te + length, "\u001aEabcd").equals(fixed + fixed), "reply after a plain one");
        // HEAD: no body follows.
        check(sent(ok + te + length, null).equals(ok + length), "HEAD");
        check(sent(ok + te + "Content-Length: 0\r\n\r\n").equals(ok + "Content-Length: 0\r\n\r\n"), "empty body");
        // Really chunked, with and without a length; plain; not HTTP.
        same("chunked with a length", ok + te + length, "6\r\n", "abcdef", "\r\n0\r\n\r\n");
        same("chunked", ok + te + "\r\n", "6\r\nabcdef\r\n0\r\n\r\n");
        same("plain", ok + length, "abcdef");
        same("request", "GET /version HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 0\r\n\r\n");
        same("short", "HT");

        // A converted plugin's class goes through it.
        Path folder = Files.createTempDirectory("loopback-replies"), original = folder.resolve("in.jar"), rewritten = folder.resolve("out.jar");
        String entry = "LoopbackRepliesTest$Server.class";
        try (var out = new ZipOutputStream(Files.newOutputStream(original)); var in = LoopbackRepliesTest.class.getResourceAsStream(entry)) {
            out.putNextEntry(new ZipEntry(entry)); out.write(in.readAllBytes()); out.closeEntry();
        }
        tvbox.runtime.BytecodeCompatibility.rewrite(original, rewritten);
        try (var loader = new URLClassLoader(new URL[] {rewritten.toUri().toURL()}, LoopbackRepliesTest.class.getClassLoader()) {
            @Override protected Class<?> loadClass(String name, boolean resolve) throws ClassNotFoundException {
                return name.equals("LoopbackRepliesTest$Server") && findLoadedClass(name) == null ? findClass(name) : super.loadClass(name, resolve);
            }
        }) {
            var open = loader.loadClass("LoopbackRepliesTest$Server").getMethod("open", Socket.class);
            opener = socket -> (OutputStream) open.invoke(null, socket);
            check(sent(ok + te + length, "\u001aEabcd").equals(fixed), "converted class keeps the header");
        }
        opener = Server::open;
        check(!sent(ok + te + length, "\u001aEabcd").equals(fixed), "the rewrite is what drops it");
        System.out.println("loopback replies ok");
    }
}
