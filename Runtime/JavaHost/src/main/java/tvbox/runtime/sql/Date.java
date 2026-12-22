package tvbox.runtime.sql;

/** Stands in for java.sql.Date, which the bundled Java runtimes lack (BytecodeCompatibility). */
public class Date extends java.util.Date {
    public Date(long time) { super(time); }
    public static Date valueOf(String text) { return new Date(Timestamp.valueOf(text.trim() + " 00:00:00").getTime()); }
    @Override public String toString() { return new java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.ROOT).format(this); }
}
