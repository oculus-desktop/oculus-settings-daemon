/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

[DBus (name = "com.feralinteractive.GameMode")]
private interface SettingsDaemon.Backends.GameMode : GLib.DBusProxy {
    public abstract int client_count { get; }
}

/** Silences notifications while a game is registered with GameMode (see Utils.GameQuiet for the rules). */
public class SettingsDaemon.Backends.GameNotifications : GLib.Object {
    private const string BUS_NAME = "com.feralinteractive.GameMode";
    private const string OBJECT_PATH = "/com/feralinteractive/GameMode";

    private GLib.Settings settings;
    private GLib.Settings? notifications = null;
    private Utils.GameQuiet quiet = new Utils.GameQuiet ();
    private GameMode? game_mode = null;

    construct {
        if (SettingsSchemaSource.get_default ().lookup ("io.elementary.notifications", true) == null) {
            return;
        }

        notifications = new GLib.Settings ("io.elementary.notifications");
        settings = new GLib.Settings ("io.elementary.settings-daemon.gaming");

        quiet.enabled = settings.get_boolean ("silence-notifications");
        quiet.do_not_disturb = notifications.get_boolean ("do-not-disturb");
        quiet.silenced_by_us = settings.get_boolean ("silenced-by-game") && quiet.do_not_disturb;

        notifications.changed["do-not-disturb"].connect (() => {
            // Our own writes arrive here too, with the value we already have
            quiet.user_changed (notifications.get_boolean ("do-not-disturb"));
            settings.set_boolean ("silenced-by-game", quiet.silenced_by_us);
        });
        settings.changed["silence-notifications"].connect (() => {
            quiet.enabled = settings.get_boolean ("silence-notifications");
            apply ();
        });

        // The daemon is started by the first game; watching its name does not start it
        Bus.watch_name (BusType.SESSION, BUS_NAME, BusNameWatcherFlags.NONE, on_appeared, on_vanished);
    }

    private void on_appeared (GLib.DBusConnection connection) {
        connection.get_proxy.begin<GameMode> (
            BUS_NAME, OBJECT_PATH, DBusProxyFlags.DO_NOT_AUTO_START, null,
            (obj, res) => {
                try {
                    game_mode = connection.get_proxy.end<GameMode> (res);
                    game_mode.g_properties_changed.connect (update_playing);
                    update_playing ();
                } catch (Error e) {
                    warning ("Can't watch GameMode: %s", e.message);
                }
            }
        );
    }

    private void on_vanished () {
        game_mode = null;
        quiet.playing = false;
        apply ();
    }

    private void update_playing () {
        var count = game_mode.get_cached_property ("ClientCount");
        quiet.playing = count != null && count.get_int32 () > 0;
        apply ();
    }

    private void apply () {
        quiet.update ();
        // Recorded before Do Not Disturb changes, so a crash in between can't leave it stuck on
        settings.set_boolean ("silenced-by-game", quiet.silenced_by_us);
        if (notifications.get_boolean ("do-not-disturb") != quiet.do_not_disturb) {
            notifications.set_boolean ("do-not-disturb", quiet.do_not_disturb);
        }
    }
}
