package tvbox.runtime;

/**
 * A plugin that ends its process: System.exit, Runtime.exit or Runtime.halt. The JVM runs inside the app on iPhone, iPad
 * and Apple TV, so the call ended the app (#9777: a source opened while going through the list to hide the dead ones).
 * BytecodeCompatibility and ReflectionDiagnostics send those calls here, and only the plugin's own call fails, as
 * android.os.Process.killProcess already does.
 */
public final class PluginExit {
    private PluginExit() { }
    public static void exit(int status) {
        throw new IllegalStateException("The plugin asked to end the app (exit " + status + ")");
    }
    public static void exit(Runtime runtime, int status) { exit(status); }
}
