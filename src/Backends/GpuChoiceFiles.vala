/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Steam, Lutris, Nexus Launcher, openbnet, the Epic Games Launcher and Quadra also get started by links, files and the command line, which choose no GPU. Their
 * startup scripts then read the choice from a file this keeps in each app's configuration folder.
 */
public class SettingsDaemon.Backends.GpuChoiceFiles : GLib.Object {
    private const string[] APPS = {
        Utils.SteamLibrary.APP_ID, Utils.LutrisLibrary.APP_ID, "org.xodusgaming.nexus", "io.github.gloriouseggroll.openbnet",
        "com.epicgames.launcher", "org.quadrahq.Quadra"
    };
    private const uint SETTLE_SECONDS = 1;

    private GLib.Settings settings;
    private DBusProxy? upower = null;
    private GLib.GenericArray<FileMonitor> monitors = new GLib.GenericArray<FileMonitor> ();
    private uint sync_id = 0;

    construct {
        settings = new GLib.Settings ("io.elementary.settings-daemon.graphics");
        settings.changed["app-gpu"].connect (queue_sync);
        // Settings only reports changes to keys that have been read
        settings.get_value ("app-gpu");

        try {
            upower = new DBusProxy.for_bus_sync (
                BusType.SYSTEM, DBusProxyFlags.NONE, null,
                "org.freedesktop.UPower", "/org/freedesktop/UPower", "org.freedesktop.UPower"
            );
            upower.g_properties_changed.connect ((changed) => {
                if (changed.lookup_value ("OnBattery", null) != null) {
                    queue_sync ();
                }
            });
        } catch (Error e) {
            debug ("UPower not available: %s", e.message);
        }

        // Installing one of them
        foreach (unowned var dir in SteamGames.app_dirs ()) {
            try {
                var monitor = File.new_for_path (dir).monitor_directory (FileMonitorFlags.WATCH_MOVES);
                monitor.changed.connect (queue_sync);
                monitors.add (monitor);
            } catch (Error e) {
                debug ("Can't watch %s: %s", dir, e.message);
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
            sync ();
            return Source.REMOVE;
        });
    }

    private void sync () {
        var gpus = Utils.GpuLaunch.gpus ();
        foreach (unowned var app_id in APPS) {
            var dir = Path.build_filename (Environment.get_home_dir (), ".var", "app", app_id, "config");
            var path = Path.build_filename (dir, Utils.GpuLaunch.CHOICE_FILE);
            if (gpus == null || !SteamGames.app_installed (app_id)) {
                FileUtils.remove (path);
                continue;
            }

            try {
                DirUtils.create_with_parents (dir, 0700);
                FileUtils.set_contents (path, Utils.GpuLaunch.choice_file (gpus, Utils.GpuLaunch.discrete_now (app_id)));
            } catch (FileError e) {
                warning ("Can't write %s: %s", path, e.message);
            }
        }
    }
}
