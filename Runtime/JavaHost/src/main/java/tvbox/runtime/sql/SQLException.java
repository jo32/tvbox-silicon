package tvbox.runtime.sql;

/** Stands in for java.sql.SQLException, which the bundled Java runtimes lack (BytecodeCompatibility). */
public class SQLException extends Exception {
    public SQLException() { }
    public SQLException(String message) { super(message); }
    public SQLException(Throwable cause) { super(cause); }
    public SQLException(String message, Throwable cause) { super(message, cause); }
}
