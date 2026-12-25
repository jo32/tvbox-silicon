package android.graphics;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.Callable;

/**
 * One comic page while an extension's own client works on it (TachiyomiSession's "image"). Extensions put a page the
 * site cut into strips back together with a Canvas (#9668), but this host has no JPEG or WebP decoder, and moving
 * millions of pixels through the interpreter takes seconds. So the page decodes to a Bitmap that has a size but no
 * pixels, a Canvas over a new Bitmap notes which part goes where, and compress() writes that list, which the app
 * draws. Reading or painting single pixels is refused, never answered wrongly.
 */
public final class PageDrawing {
    private static final ThreadLocal<PageDrawing> CURRENT = new ThreadLocal<>();
    private static final byte[] MARK = "tvbox-page-drawing\n".getBytes(StandardCharsets.US_ASCII);

    private final byte[] page;
    private final int width, height;

    private PageDrawing(byte[] page, int width, int height) { this.page = page; this.width = width; this.height = height; }

    /** Runs {@code work} with {@code page} as the picture on this thread; 0 × 0 when the bytes are no picture yet. */
    public static <T> T during(byte[] page, int width, int height, Callable<T> work) throws Exception {
        PageDrawing previous = CURRENT.get();
        CURRENT.set(new PageDrawing(page, width, height));
        try { return work.call(); }
        finally { if (previous == null) CURRENT.remove(); else CURRENT.set(previous); }
    }

    /** The page's own bytes, as the site sent them, or null outside {@link #during}. */
    public static byte[] page() { PageDrawing current = CURRENT.get(); return current == null ? null : current.page; }

    static boolean active() { return CURRENT.get() != null; }

    /** The page as a Bitmap without pixels, or null when {@code bytes} are something else. */
    static Bitmap decode(byte[] bytes, BitmapFactory.Options options) {
        PageDrawing current = CURRENT.get();
        if (current == null || current.width <= 0 || current.height <= 0 || !Arrays.equals(bytes, current.page)) return null;
        if (options != null) {
            options.outWidth = current.width; options.outHeight = current.height;
            options.outMimeType = "image/jpeg"; options.outConfig = Bitmap.Config.ARGB_8888;
        }
        return Bitmap.page(current.width, current.height);
    }

    /** What compress() writes for a noted drawing: each part is [left, top, right, bottom] of the page, then of the result. */
    static byte[] encode(int width, int height, List<float[]> parts) {
        var text = new StringBuilder("{\"width\":").append(width).append(",\"height\":").append(height).append(",\"parts\":[");
        for (int i = 0; i < parts.size(); i++) text.append(i == 0 ? "" : ",").append(Arrays.toString(parts.get(i)));
        byte[] json = text.append("]}").toString().getBytes(StandardCharsets.UTF_8);
        byte[] out = Arrays.copyOf(MARK, MARK.length + json.length);
        System.arraycopy(json, 0, out, MARK.length, json.length);
        return out;
    }

    /** The JSON of a noted drawing, or null when {@code bytes} are not one. */
    public static String drawing(byte[] bytes) {
        if (bytes.length < MARK.length || !Arrays.equals(bytes, 0, MARK.length, MARK, 0, MARK.length)) return null;
        return new String(bytes, MARK.length, bytes.length - MARK.length, StandardCharsets.UTF_8);
    }

    /** Copies noted onto one Bitmap. */
    static final class Notes {
        final boolean page;
        final List<float[]> parts = new ArrayList<>();
        Notes(boolean page) { this.page = page; }
        void add(Rect from, RectF to, float dx, float dy) {
            if (parts.size() >= 10_000) throw new UnsupportedOperationException("Too many parts in one page");
            parts.add(new float[]{from.left, from.top, from.right, from.bottom, to.left + dx, to.top + dy, to.right + dx, to.bottom + dy});
        }
    }
}
