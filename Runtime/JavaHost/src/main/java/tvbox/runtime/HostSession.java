package tvbox.runtime;

import org.json.JSONObject;

/**
 * One opened source of one archive, whatever its API: a CatVod spider
 * (PluginSession) or a Tachiyomi source (TachiyomiSession). request returns the
 * result payload as JSON text; failures are thrown and turned into the
 * {"error": ...} envelope by NativeProbe.failure / InProcessHost.
 */
public interface HostSession {
    String request(JSONObject params) throws Exception;

    /** Releases this source only; a shared plugin runtime stays loaded. */
    void closeSource() throws Exception;
}
