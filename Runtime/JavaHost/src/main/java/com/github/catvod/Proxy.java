package com.github.catvod;

/**
 * FongMi's new spider SDK: the app's local proxy. Spiders add {@code do=jar&siteKey=…} and the host hands
 * those requests to the source's {@code Spider.proxy} (see NativeProbe).
 */
public final class Proxy {
    private Proxy() { }

    /**
     * The port of the app's {@code /proxy} server, as in FongMi's SDK. Without it a plugin that asks for the port by
     * reflection probes 127.0.0.1 from 8964 upward for {@code /proxy}: about a thousand refused connections, each
     * printed with two stack traces, every time its host starts (#3648).
     */
    public static int getPort() { return tvbox.runtime.CloudDriveBridge.standardPort(); }

    public static String getUrl() { return getUrl(true); }

    /** {@code local=false} asks for an address other devices can reach; the bridge serves both alike. */
    public static String getUrl(boolean local) { return tvbox.runtime.CloudDriveBridge.getUrl(); }
}
