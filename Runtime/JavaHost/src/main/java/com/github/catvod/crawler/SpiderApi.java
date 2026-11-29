package com.github.catvod.crawler;

import com.google.gson.JsonArray;

/**
 * Host callbacks that XBPQ/HBPQ-family jars declare ({@code Spider.initApi(SpiderApi)}). The host never hands
 * one out, as on FongMi, and those spiders check for null; the class only has to exist, or the JVM can't list
 * their methods and the whole source fails with NoClassDefFoundError.
 */
public class SpiderApi {
    public void log(String text) { SpiderDebug.log(text); }

    /** The local proxy's port, or "" before it runs. */
    public String getPort() {
        String address = getAddress(true);
        return address.isEmpty() ? "" : String.valueOf(java.net.URI.create(address).getPort());
    }

    /** The local proxy's root address ending in {@code /}, or "" before it runs. */
    public String getAddress(boolean local) {
        try {
            String url = com.github.catvod.Proxy.getUrl(local);
            return url.substring(0, url.lastIndexOf('/') + 1);
        } catch (IllegalStateException notRunning) {
            return "";
        }
    }

    /** No web view here: null makes the spider fetch the page itself. */
    public String webParse(String url, String extra) { return null; }

    /** No batch request service: null makes the spider request one by one. */
    public String multiReq(JsonArray requests) { return null; }
}
