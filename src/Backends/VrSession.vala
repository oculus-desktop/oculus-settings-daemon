/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Someone wearing a headset touches neither mouse nor keyboard, and a locked screen can stall the game being streamed.
 * While the VR server (WiVRn) has a headset connected, hold a session idle inhibitor. The server blocks sleep itself.
 */
public class SettingsDaemon.Backends.VrSession : GLib.Object {
    private const string SERVER = "io.github.wivrn.Server";
    private const uint32 INHIBIT_IDLE = 8;

    private DBusProxy? server = null;
    private SessionManager? session = null;
    private uint32 cookie = 0;

    construct {
        connect_server.begin ();
    }

    private async void connect_server () {
        try {
            session = yield Bus.get_proxy<SessionManager> (SESSION, "org.gnome.SessionManager", "/org/gnome/SessionManager");
            server = yield new DBusProxy.for_bus (
                BusType.SESSION, DBusProxyFlags.DO_NOT_AUTO_START, null, SERVER, "/io/github/wivrn/Server", SERVER
            );
        } catch (Error e) {
            warning ("Cannot watch for a VR headset: %s", e.message);
            return;
        }

        // Methods, not lambdas: those would keep this alive for as long as the proxy it owns
        server.g_properties_changed.connect (update);
        server.notify["g-name-owner"].connect (update);
        update ();
    }

    private void update () {
        var value = server.g_name_owner != null ? server.get_cached_property ("HeadsetConnected") : null;
        var connected = value != null && value.get_boolean ();

        try {
            if (connected && cookie == 0) {
                cookie = session.inhibit ("com.oculusdesktop.settings-daemon", 0, "A VR headset is connected", INHIBIT_IDLE);
            } else if (!connected && cookie != 0) {
                var held = cookie;
                cookie = 0;
                session.uninhibit (held);
            }
        } catch (Error e) {
            debug ("Cannot change the VR idle inhibitor: %s", e.message);
        }
    }
}
