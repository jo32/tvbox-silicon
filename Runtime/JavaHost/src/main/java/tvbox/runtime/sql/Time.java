package tvbox.runtime.sql;

/** Stands in for java.sql.Time, which the bundled Java runtimes lack (BytecodeCompatibility). */
public class Time extends java.util.Date {
    public Time(long time) { super(time); }
    public static Time valueOf(String text) { return new Time(Timestamp.valueOf("1970-01-01 " + text.trim()).getTime()); }
    @Override public String toString() { return new java.text.SimpleDateFormat("HH:mm:ss", java.util.Locale.ROOT).format(this); }
}
