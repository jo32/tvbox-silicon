package android.widget;

import android.content.Context;

/** Adapter rows side by side. A plugin class that shows one doesn't load without it, whether or not it is ever shown; here its items are listed one below the other. */
public class GridView extends AbsListView {
    public static final int AUTO_FIT = -1, NO_STRETCH = 0, STRETCH_SPACING = 1, STRETCH_COLUMN_WIDTH = 2, STRETCH_SPACING_UNIFORM = 3;
    private int columns = 1, columnWidth, horizontalSpacing, verticalSpacing, stretchMode = STRETCH_COLUMN_WIDTH, gravity = android.view.Gravity.START;
    public GridView(Context context) { super(context); }
    public GridView(Context context, android.util.AttributeSet attrs) { super(context); }
    public GridView(Context context, android.util.AttributeSet attrs, int defStyleAttr) { super(context); }
    public void setNumColumns(int value) { columns = value; }
    public int getNumColumns() { return columns; }
    public void setColumnWidth(int value) { columnWidth = value; }
    public int getColumnWidth() { return columnWidth; }
    public int getRequestedColumnWidth() { return columnWidth; }
    public void setHorizontalSpacing(int value) { horizontalSpacing = value; }
    public int getHorizontalSpacing() { return horizontalSpacing; }
    public int getRequestedHorizontalSpacing() { return horizontalSpacing; }
    public void setVerticalSpacing(int value) { verticalSpacing = value; }
    public int getVerticalSpacing() { return verticalSpacing; }
    public void setStretchMode(int value) { stretchMode = value; }
    public int getStretchMode() { return stretchMode; }
    public void setGravity(int value) { gravity = value; }
    public int getGravity() { return gravity; }
    public void smoothScrollByOffset(int offset) { }
}
