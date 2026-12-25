/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

[DBus (name = "org.gnome.SessionManager")]
internal interface SettingsDaemon.Backends.SessionManager : GLib.Object {
    public abstract uint32 inhibit (string app_id, uint32 toplevel_xid, string reason, uint32 flags) throws GLib.Error;
    public abstract void uninhibit (uint32 cookie) throws GLib.Error;
}

/**
 * Game controllers are not seen by the compositor's idle timer, so playing with one for a while would dim
 * the screen and lock the session. While a controller is being used, hold a session idle inhibitor, and let
 * go of it a minute after the last input.
 */
public class SettingsDaemon.Backends.GamepadActivity : GLib.Object {
    private const uint32 INHIBIT_IDLE = 8;
    private const uint SETTLE_SECONDS = 60;
    // Sticks rest near the centre and drift; only count a decisive push so a worn stick cannot keep the screen on.
    private const double AXIS_THRESHOLD = 0.5;

    private Manette.Monitor monitor;
    private SessionManager? session = null;
    private uint32 cookie = 0;
    private uint release_id = 0;
    private bool connecting = false;

    construct {
        monitor = new Manette.Monitor ();
        monitor.device_connected.connect (watch);
        var iter = monitor.iterate ();
        Manette.Device? device;
        while (iter.next (out device)) {
            watch (device);
        }
    }

    private void watch (Manette.Device device) {
        device.event.connect (on_event);
    }

    private void on_event (Manette.Event event) {
        switch (event.get_event_type ()) {
            case Manette.EventType.EVENT_BUTTON_PRESS:
            case Manette.EventType.EVENT_HAT:
                break;
            case Manette.EventType.EVENT_ABSOLUTE:
                uint16 axis;
                double value;
                event.get_absolute (out axis, out value);
                if (value.abs () < AXIS_THRESHOLD) {
                    return;
                }
                break;
            default:
                return;
        }

        if (release_id != 0) {
            GLib.Source.remove (release_id);
        }
        release_id = GLib.Timeout.add_seconds (SETTLE_SECONDS, () => {
            release_id = 0;
            release ();
            return GLib.Source.REMOVE;
        });

        if (cookie == 0 && !connecting) {
            acquire.begin ();
        }
    }

    private async void acquire () {
        connecting = true;
        try {
            if (session == null) {
                session = yield GLib.Bus.get_proxy<SessionManager> (SESSION, "org.gnome.SessionManager", "/org/gnome/SessionManager");
            }
            cookie = session.inhibit ("com.oculusdesktop.settings-daemon", 0, "Playing with a game controller", INHIBIT_IDLE);
            // The input may have stopped while the call was in flight.
            if (release_id == 0) {
                release ();
            }
        } catch (GLib.Error e) {
            debug ("Cannot inhibit idle for game controller: %s", e.message);
        }
        connecting = false;
    }

    private void release () {
        if (cookie == 0 || session == null) {
            return;
        }

        try {
            session.uninhibit (cookie);
        } catch (GLib.Error e) {
            debug ("Cannot release idle inhibitor: %s", e.message);
        }
        cookie = 0;
    }

    ~GamepadActivity () {
        release ();
    }
}
