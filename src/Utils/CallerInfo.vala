/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Finds out which Flatpak app is on the other end of a D-Bus call, the way xdg-desktop-portal does.
 *
 * Sandboxed apps reach the session bus through xdg-dbus-proxy, which runs inside the app's own sandbox root, so the
 * process ID the bus reports for the caller has the app's `/.flatpak-info` at `/proc/<pid>/root/.flatpak-info`.
 * The caller cannot choose the answer. The same code lives in oculus-terminal (Launcher); see
 * docs/adr/0016-sandbox-bridges.md.
 */
namespace SettingsDaemon.Utils.CallerInfo {
    // Set by tests to stand in for the sandbox
    internal static string? proc_root_path = null;

    /**
     * @return the Flatpak app ID of the caller, or null when the caller is not a Flatpak app (or cannot be told).
     */
    public async string? app_id (DBusConnection connection, string sender) {
        try {
            var reply = yield connection.call (
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                "GetConnectionCredentials", new Variant ("(s)", sender), new VariantType ("(a{sv})"),
                DBusCallFlags.NONE, -1
            );

            var credentials = reply.get_child_value (0);
            var pid = credentials.lookup_value ("ProcessID", VariantType.UINT32);
            if (pid == null) {
                return null;
            }

            return app_id_of_pid (pid.get_uint32 (), proc_root_path ?? "/proc");
        } catch (Error e) {
            warning ("Could not look up the caller %s: %s", sender, e.message);
            return null;
        }
    }

    public string? app_id_of_pid (uint pid, string proc_root = "/proc") {
        return app_id_from_info_file (Path.build_filename (proc_root, pid.to_string (), "root", ".flatpak-info"));
    }

    public string? app_id_from_info_file (string path) {
        var key_file = new KeyFile ();
        try {
            key_file.load_from_file (path, KeyFileFlags.NONE);
            var name = key_file.get_string ("Application", "name");
            return GLib.Application.id_is_valid (name) ? name : null;
        } catch (Error e) {
            // Not in a Flatpak sandbox, or the process is gone
            return null;
        }
    }
}
