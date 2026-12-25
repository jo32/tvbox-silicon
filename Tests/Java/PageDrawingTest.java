import android.graphics.*;
import java.io.*;
import org.json.*;

/** An extension that puts a cut page back together gets a page without pixels, and its copies come out as a list (#9668). */
public final class PageDrawingTest {
    static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }

    public static void main(String[] args) throws Exception {
        byte[] page = {(byte) 0xff, (byte) 0xd8, 1, 2, 3};
        check(BitmapFactory.decodeByteArray(page, 0, page.length) == null, "Outside a page's own call a JPEG stays unreadable");
        byte[] output = PageDrawing.during(page, 100, 45, () -> {
            var bounds = new BitmapFactory.Options(); bounds.inJustDecodeBounds = true;
            check(BitmapFactory.decodeStream(new ByteArrayInputStream(page), null, bounds) == null && bounds.outWidth == 100 && bounds.outHeight == 45, "Bounds");
            check(BitmapFactory.decodeByteArray(new byte[]{1, 2}, 0, 2) == null, "Other bytes are not the page");
            Bitmap input = BitmapFactory.decodeStream(new ByteArrayInputStream(page));
            Bitmap result = Bitmap.createBitmap(input.getWidth(), input.getHeight(), Bitmap.Config.ARGB_8888);
            var canvas = new Canvas(result);
            canvas.drawBitmap(input, new Rect(0, 20, 100, 45), new Rect(0, 0, 100, 25), null);
            canvas.translate(0, 25);
            canvas.drawBitmap(input, new Rect(0, 0, 100, 20), new Rect(0, 0, 100, 20), null);
            boolean refused = false;
            try { input.getPixel(0, 0); } catch (UnsupportedOperationException expected) { refused = true; }
            check(refused, "A page's pixels must be refused, not answered wrongly");
            var out = new ByteArrayOutputStream();
            check(result.compress(Bitmap.CompressFormat.JPEG, 90, out), "compress");
            return out.toByteArray();
        });
        var drawing = new JSONObject(PageDrawing.drawing(output));
        check(drawing.getInt("width") == 100 && drawing.getInt("height") == 45, "Size");
        check(drawing.getJSONArray("parts").length() == 2, "Parts");
        check(drawing.getJSONArray("parts").getJSONArray(1).toString().replace(".0", "").equals("[0,0,100,20,0,25,100,45]"), "Second part: " + drawing);
        check(PageDrawing.drawing(page) == null && PageDrawing.page() == null, "Nothing is left behind");
        Bitmap plain = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888);
        plain.setPixel(0, 0, 0xff112233);
        check(plain.getPixel(0, 0) == 0xff112233, "Ordinary bitmaps keep their pixels");
        System.out.println("PAGE_DRAWING_OK");
    }
}
