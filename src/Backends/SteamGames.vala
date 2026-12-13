/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Lists installed Steam games in the Applications menu. Steam's own shortcuts stay inside its sandbox, so this watches
 * its library files and keeps one launcher per game in ~/.local/share/applications.
 */
public class SettingsDaemon.Backends.SteamGames : GLib.Object {
    // Steam rewrites its manifests many times while downloading
    private const uint SETTLE_SECONDS = 3;

    private GLib.Settings settings;
    private GLib.GenericArray<FileMonitor> monitors = new GLib.GenericArray<FileMonitor> ();
    private uint sync_id = 0;

    construct {
        settings = new GLib.Settings ("io.elementary.settings-daemon.gaming");
        settings.changed["games-in-menu"].connect (queue_sync);
        queue_sync ();
    }

    private void queue_sync () {
        if (sync_id != 0) {
            return;
        }

        sync_id = Timeout.add_seconds (SETTLE_SECONDS, () => {
            sync_id = 0;
            sync ();
            return Source.REMOVE;
        });
    }

    /** Where Flatpak keeps the apps of the user and the system installation. */
    public static string[] app_dirs () {
        unowned var system = Environment.get_variable ("FLATPAK_SYSTEM_DIR");
        return {
            Path.build_filename (Environment.get_user_data_dir (), "flatpak", "app"),
            Path.build_filename (system ?? "/var/lib/flatpak", "app")
        };
    }

    public static bool app_installed (string app_id) {
        foreach (unowned var dir in app_dirs ()) {
            if (FileUtils.test (Path.build_filename (dir, app_id), FileTest.IS_DIR)) {
                return true;
            }
        }

        return false;
    }

    private void sync () {
        unowned var home = Environment.get_home_dir ();
        var root = Utils.SteamLibrary.find_root (home);

        var games = new GLib.HashTable<string, Utils.SteamLibrary.Game> (str_hash, str_equal);
        if (root != null && settings.get_boolean ("games-in-menu") && app_installed (Utils.SteamLibrary.APP_ID)) {
            games = Utils.SteamLibrary.installed_games (root, home);
        }

        Utils.SteamLibrary.sync_launchers (
            games, root, home, Path.build_filename (Environment.get_user_data_dir (), "applications")
        );

        watch (home, root);
    }

    private void watch (string home, string? root) {
        for (int i = 0; i < monitors.length; i++) {
            monitors[i].cancel ();
        }
        monitors = new GLib.GenericArray<FileMonitor> ();

        // Installing or removing Steam
        foreach (unowned var dir in app_dirs ()) {
            watch_directory (dir);
        }

        if (root == null) {
            // Steam has not run yet: wait for its directories to appear, one level at a time
            var path = Path.build_filename (home, ".var", "app");
            string[] below = { Utils.SteamLibrary.APP_ID, ".local", "share", "Steam" };
            foreach (unowned var part in below) {
                watch_directory (path);
                path = Path.build_filename (path, part);
            }
            watch_directory (path);
        } else {
            foreach (unowned var dir in Utils.SteamLibrary.library_dirs (root, home)) {
                watch_directory (dir);
            }
        }
    }

    private void watch_directory (string path) {
        try {
            var monitor = File.new_for_path (path).monitor_directory (FileMonitorFlags.WATCH_MOVES);
            monitor.changed.connect (queue_sync);
            monitors.add (monitor);
        } catch (Error e) {
            debug ("Can't watch %s: %s", path, e.message);
        }
    }
}
