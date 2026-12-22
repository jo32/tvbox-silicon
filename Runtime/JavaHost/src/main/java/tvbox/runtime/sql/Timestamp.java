package tvbox.runtime.sql;

/** Stands in for java.sql.Timestamp, to the millisecond, which the bundled Java runtimes lack (BytecodeCompatibility). */
public class Timestamp extends java.util.Date {
    public Timestamp(long time) { super(time); }
    public static Timestamp valueOf(String text) {
        var date = java.time.LocalDateTime.parse(text.trim().replace(' ', 'T'));
        return new Timestamp(date.atZone(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli());
    }
    @Override public String toString() { return new java.text.SimpleDateFormat("yyyy-MM-dd HH:mm:ss.S", java.util.Locale.ROOT).format(this); }
}
