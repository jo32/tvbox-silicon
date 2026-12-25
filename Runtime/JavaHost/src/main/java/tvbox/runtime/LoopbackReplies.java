package tvbox.runtime;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;

/**
 * The replies a plugin's own server on this device sends (BytecodeCompatibility sends Socket.getOutputStream here). A
 * plugin's drive proxy copies its drive's headers onto its reply, also "Transfer-Encoding: chunked" when the drive sends
 * in chunks, though NanoHTTPD then sends the body plain with a Content-Length. Android's players let that pass; iOS
 * refuses the reply (NSURLErrorDomain -1017), so nothing played (#9965). The header is left out of such a reply. A body
 * that really is chunked keeps it, and anything that isn't an HTTP reply passes as it is.
 */
public final class LoopbackReplies {
    private LoopbackReplies() {}

    public static OutputStream outputStream(Socket socket) throws IOException {
        OutputStream out = socket.getOutputStream();
        InetAddress address = socket.getLocalAddress();
        return address != null && address.isLoopbackAddress() ? new Replies(out) : out;
    }

    static final class Replies extends OutputStream {
        private static final byte[] START = "HTTP/1.".getBytes(StandardCharsets.ISO_8859_1);
        private static final int LONGEST_HEAD = 64 << 10;
        private final OutputStream out;
        /** The head so far, or a complete one held until its body shows how it is sent. */
        private final ByteArrayOutputStream head = new ByteArrayOutputStream();
        private final ByteArrayOutputStream body = new ByteArrayOutputStream();
        /** The held head without the header; null while none is held. */
        private byte[] corrected;
        /** What is left of the current reply's body, and the held reply's length. */
        private long left, length;
        private int flushes;
        /** Everything from here on passes untouched: not HTTP, or a body whose end isn't known. */
        private boolean plain;

        Replies(OutputStream out) { this.out = out; }

        @Override public void write(int value) throws IOException { write(new byte[] {(byte) value}, 0, 1); }

        @Override public void write(byte[] bytes, int offset, int count) throws IOException {
            while (count > 0) {
                if (plain) { out.write(bytes, offset, count); return; }
                if (left > 0) {
                    int part = (int) Math.min(left, count);
                    out.write(bytes, offset, part);
                    left -= part; offset += part; count -= part;
                } else if (corrected != null) {
                    body.write(bytes, offset, count);
                    count = 0;
                    Boolean chunked = chunked(body.toByteArray(), length);
                    if (chunked != null) release(chunked);
                } else {
                    head.write(bytes[offset]);
                    offset++; count--;
                    int size = head.size();
                    if (size <= START.length && bytes[offset - 1] != START[size - 1] || size > LONGEST_HEAD) pass();
                    else if (bytes[offset - 1] == '\n' && size > 4) finishHead();
                }
            }
        }

        /** Sends what was collected and lets the rest of the connection through. */
        private void pass() throws IOException {
            plain = true;
            head.writeTo(out);
            head.reset();
        }

        private void finishHead() throws IOException {
            byte[] bytes = head.toByteArray();
            int end = bytes.length;
            if (bytes[end - 4] != '\r' || bytes[end - 3] != '\n' || bytes[end - 2] != '\r') return;
            String[] lines = new String(bytes, StandardCharsets.ISO_8859_1).split("\r\n");
            StringBuilder kept = new StringBuilder();
            long size = -1;
            boolean chunked = false;
            for (String line : lines) {
                int colon = line.indexOf(':');
                String name = colon < 0 ? "" : line.substring(0, colon).trim(), value = line.substring(colon + 1).trim();
                if (name.equalsIgnoreCase("Transfer-Encoding") && value.equalsIgnoreCase("chunked")) { chunked = true; continue; }
                if (name.equalsIgnoreCase("Content-Length")) {
                    try { size = Long.parseLong(value); } catch (NumberFormatException error) { size = -1; }
                }
                kept.append(line).append("\r\n");
            }
            if (size < 0) { pass(); return; }
            if (!chunked) {
                head.writeTo(out);
                head.reset();
                left = size;
                return;
            }
            corrected = kept.append("\r\n").toString().getBytes(StandardCharsets.ISO_8859_1);
            length = size; flushes = 0;
            if (size == 0) release(false);
        }

        /** Whether a body starts with a chunk's size line; null while it could still be either. */
        static Boolean chunked(byte[] body, long length) {
            int digits = 0;
            while (digits < body.length && Character.digit(body[digits], 16) >= 0) digits++;
            if (digits > 16) return false;
            if (digits < body.length) {
                if (digits == 0 || body[digits] != '\r' && body[digits] != ';') return false;
                if (body[digits] == ';' || digits + 1 < body.length) return body[digits] == ';' || body[digits + 1] == '\n';
            }
            // A chunked body is longer than what it carries.
            return body.length >= length ? Boolean.FALSE : null;
        }

        private void release(boolean chunked) throws IOException {
            if (chunked) { plain = true; head.writeTo(out); }
            else out.write(corrected);
            head.reset();
            corrected = null;
            byte[] start = body.toByteArray();
            body.reset();
            left = length;
            if (start.length > 0) write(start, 0, start.length);
        }

        /** A server flushes the head before the body: the head waits for it. Flushed again, it has none (HEAD). */
        @Override public void flush() throws IOException {
            if (corrected != null) {
                if (++flushes < 2 || body.size() > 0) return;
                release(false);
                left = 0;
            }
            out.flush();
        }

        @Override public void close() throws IOException {
            if (corrected != null) release(false);
            else if (head.size() > 0) pass();
            out.close();
        }
    }
}
