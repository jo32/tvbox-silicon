package android.graphics.drawable;

import android.content.res.ColorStateList;

/** A button's touch feedback around its content. There is no touch animation here, so it draws as its content; the mask only bounds the ripple. */
public class RippleDrawable extends LayerDrawable {
    public static final int RADIUS_AUTO = -1;
    private ColorStateList color;
    private int radius = RADIUS_AUTO;
    public RippleDrawable(ColorStateList color, Drawable content, Drawable mask) {
        super(content == null ? new Drawable[0] : new Drawable[]{content});
        if (color == null) throw new IllegalArgumentException("RippleDrawable requires a non-null color");
        this.color = color;
    }
    public void setColor(ColorStateList color) { this.color = color; }
    public ColorStateList getEffectColor() { return color; }
    public void setRadius(int radius) { this.radius = radius; }
    public int getRadius() { return radius; }
    @Override public boolean isStateful() { return true; }
}
