/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Gives each installed Lutris game its own launcher in ~/.local/share/applications, so it shows in the Applications
 * menu and its windows get their own Dock icon.
 */
public class SettingsDaemon.Backends.LutrisGames : GLib.Object {
    // Lutris writes its database several times while installing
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

    private void sync () {
        unowned var home = Environment.get_home_dir ();
        watch (home);

        var games = new GLib.GenericArray<Utils.LutrisLibrary.Game> ();
        if (settings.get_boolean ("games-in-menu") && SteamGames.app_installed (Utils.LutrisLibrary.APP_ID)) {
            var installed = Utils.LutrisLibrary.installed_games (home);
            if (installed == null) {
                // Busy: keep the launchers there are until the next change
                return;
            }
            games = installed;
        }

        Utils.LutrisLibrary.sync_launchers (games, Environment.get_user_data_dir ());
    }

    private void watch (string home) {
        for (int i = 0; i < monitors.length; i++) {
            monitors[i].cancel ();
        }
        monitors = new GLib.GenericArray<FileMonitor> ();

        // Installing or removing Lutris
        foreach (unowned var dir in SteamGames.app_dirs ()) {
            watch_directory (dir);
        }

        // Before Lutris has run, this waits for its directories to appear, one level at a time
        var path = Path.build_filename (home, ".var", "app");
        watch_directory (path);
        string[] below = { Utils.LutrisLibrary.APP_ID, "data", "lutris" };
        foreach (unowned var part in below) {
            path = Path.build_filename (path, part);
            watch_directory (path);
        }
        watch_directory (Path.build_filename (path, "games"));
    }

    private void watch_directory (string path) {
        if (!FileUtils.test (path, FileTest.IS_DIR)) {
            return;
        }

        try {
            var monitor = File.new_for_path (path).monitor_directory (FileMonitorFlags.WATCH_MOVES);
            monitor.changed.connect (queue_sync);
            monitors.add (monitor);
        } catch (Error e) {
            debug ("Can't watch %s: %s", path, e.message);
        }
    }
}
