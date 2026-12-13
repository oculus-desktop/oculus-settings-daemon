/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Lutris writes its own menu and desktop shortcuts, which don't say which GPU to use. This adds the discrete GPU
 * preference to them, both to the ones already there and to new ones.
 */
public class SettingsDaemon.Backends.GameLauncherGpu : GLib.Object {
    private const uint SETTLE_SECONDS = 2;

    private GLib.GenericArray<FileMonitor> monitors = new GLib.GenericArray<FileMonitor> ();
    private string[] directories = {};
    private uint sync_id = 0;

    construct {
        directories += Path.build_filename (Environment.get_user_data_dir (), "applications");
        unowned var desktop = Environment.get_user_special_dir (UserDirectory.DESKTOP);
        // An unset desktop folder is the home folder
        if (desktop != null && desktop != Environment.get_home_dir ()) {
            directories += desktop;
        }

        DirUtils.create_with_parents (directories[0], 0755);
        foreach (unowned var directory in directories) {
            try {
                var monitor = File.new_for_path (directory).monitor_directory (FileMonitorFlags.WATCH_MOVES);
                monitor.changed.connect (queue_sync);
                monitors.add (monitor);
            } catch (Error e) {
                debug ("Can't watch %s: %s", directory, e.message);
            }
        }

        queue_sync ();
    }

    private void queue_sync () {
        if (sync_id != 0) {
            return;
        }

        sync_id = Timeout.add_seconds (SETTLE_SECONDS, () => {
            sync_id = 0;
            foreach (unowned var directory in directories) {
                Utils.GameLaunchers.prefer_discrete_gpu (directory);
            }
            return Source.REMOVE;
        });
    }
}
