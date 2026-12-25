/*
 * Copyright 2024 elementary, Inc. (https://elementary.io)
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace SettingsDaemon.Utils {
    // Set by tests to point elsewhere
    internal static string? proc_cmdline_path = null;
    internal static string? ostree_booted_path = null;

    public static bool is_running_in_demo_mode () {
        var proc_cmdline = File.new_for_path (proc_cmdline_path ?? "/proc/cmdline");
        try {
            var @is = proc_cmdline.read ();
            var dis = new DataInputStream (@is);

            var line = dis.read_line ();
            if ("boot=casper" in line || "boot=live" in line || "rd.live.image" in line) {
                return true;
            }
        } catch (Error e) {
            critical ("Couldn't detect if running in Demo Mode: %s", e.message);
        }

        return false;
    }

    /** True on image-based bootc/ostree systems such as Oculus Desktop. */
    public static bool is_bootc () {
        return FileUtils.test (ostree_booted_path ?? "/run/ostree-booted", FileTest.EXISTS);
    }

    public static bool is_sysupdate () {
        var proc_cmdline = File.new_for_path (proc_cmdline_path ?? "/proc/cmdline");
        try {
            var @is = proc_cmdline.read ();
            var dis = new DataInputStream (@is);

            var line = dis.read_line ();
            if ("mount.usr=dissect" in line) {
                return true;
            }
        } catch (Error e) {
            critical ("Couldn't detect if running Sysupdate: %s", e.message);
        }

        return false;
    }
}
