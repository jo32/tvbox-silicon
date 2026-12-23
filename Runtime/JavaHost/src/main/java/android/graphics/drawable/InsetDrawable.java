package android.graphics.drawable;

import android.graphics.Canvas;

/** A background drawn smaller than its view; the host only reads its color. */
public class InsetDrawable extends Drawable {
    private Drawable content;
    public InsetDrawable(Drawable content, int inset) { this.content = content; }
    public InsetDrawable(Drawable content, float inset) { this.content = content; }
    public InsetDrawable(Drawable content, int left, int top, int right, int bottom) { this.content = content; }
    public InsetDrawable(Drawable content, float left, float top, float right, float bottom) { this.content = content; }
    public Drawable getDrawable() { return content; }
    public void setDrawable(Drawable value) { content = value; }
    @Override public boolean isStateful() { return content != null && content.isStateful(); }
    @Override public void draw(Canvas canvas) { if (content != null) content.draw(canvas); }
    @Override public Integer tvboxColor(int[] viewState) { return content == null ? null : content.tvboxColor(viewState); }
}
