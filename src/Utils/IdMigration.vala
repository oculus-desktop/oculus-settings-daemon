// orbylis-keep-file
/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * The panel and System Settings were renamed to org.orbylis.panel and org.orbylis.settings. This carries over what a
 * person's session keeps under the old IDs: default apps, notification choices, the panel command kept by a key and portal permissions. (The dock maps
 * its own pins.) Each step only acts on what still names an old ID, so running it again changes nothing.
 */
namespace SettingsDaemon.Utils.IdMigration {
    public const string[] OLD_IDS = { "com.oculusdesktop.settings", "com.oculusdesktop.wingpanel" };
    public const string[] NEW_IDS = { "org.orbylis.settings", "org.orbylis.panel" };

    private const string NOTIFICATIONS = "io.elementary.notifications";
    private const string BEHAVIOR = "io.elementary.desktop.wm.behavior";
    private const string[] COMMAND_KEYS = { "overlay-action", "panel-main-menu-action" };
    private const string STORE = "org.freedesktop.impl.portal.PermissionStore";
    private const string STORE_PATH = "/org/freedesktop/impl/portal/PermissionStore";
    private const string[] TABLES = {
        "background", "desktop-used-apps", "devices", "inhibit", "location", "notifications", "remote-desktop",
        "screencast", "screenshot", "wallpaper"
    };

    /** The text of a mimeapps.list with the old desktop IDs replaced */
    public string replace_desktop_ids (string text) {
        var result = text;
        for (int i = 0; i < OLD_IDS.length; i++) {
            result = result.replace (OLD_IDS[i] + ".desktop", NEW_IDS[i] + ".desktop");
        }

        return result;
    }

    public void mimeapps (string config_dir, string data_dir) {
        string[] paths = {
            Path.build_filename (config_dir, "mimeapps.list"),
            Path.build_filename (config_dir, "pantheon-mimeapps.list"),
            Path.build_filename (data_dir, "applications", "mimeapps.list")
        };

        foreach (unowned var path in paths) {
            try {
                if (!FileUtils.test (path, FileTest.EXISTS)) {
                    continue;
                }

                string text;
                FileUtils.get_contents (path, out text);
                var changed = replace_desktop_ids (text);
                if (changed != text) {
                    // Through GFile, which writes through a symlink rather than replacing it
                    File.new_for_path (path).replace_contents (changed.data, null, false, FileCreateFlags.NONE, null);
                }
            } catch (Error e) {
                warning ("Could not update %s: %s", path, e.message);
            }
        }
    }

    public void notifications () {
        var source = SettingsSchemaSource.get_default ();
        var parent = source != null ? source.lookup (NOTIFICATIONS, true) : null;
        var schema = source != null ? source.lookup (NOTIFICATIONS + ".applications", true) : null;
        if (parent == null || schema == null) {
            return;
        }

        var path = parent.get_path () + "applications/%s/";
        for (int i = 0; i < OLD_IDS.length; i++) {
            var old = new Settings.full (schema, null, path.printf (OLD_IDS[i]));
            var current = new Settings.full (schema, null, path.printf (NEW_IDS[i]));
            foreach (unowned var key in schema.list_keys ()) {
                var value = old.get_user_value (key);
                if (value == null) {
                    continue;
                }

                if (current.get_user_value (key) == null) {
                    current.set_value (key, value);
                }

                old.reset (key);
            }
        }
    }

    /** A stored command that starts the panel by its old name no longer matches the choices Settings offers */
    public void commands () {
        var source = SettingsSchemaSource.get_default ();
        var schema = source != null ? source.lookup (BEHAVIOR, true) : null;
        if (schema == null) {
            return;
        }

        var behavior = new Settings (BEHAVIOR);
        foreach (unowned var key in COMMAND_KEYS) {
            if (!schema.has_key (key) || behavior.get_user_value (key) == null) {
                continue;
            }

            var command = behavior.get_string (key);
            for (int i = 0; i < OLD_IDS.length; i++) {
                if (command.has_prefix (OLD_IDS[i] + " ")) {
                    behavior.set_string (key, NEW_IDS[i] + command.substring (OLD_IDS[i].length));
                }
            }
        }
    }

    private async Variant store_call (DBusConnection connection, string method, Variant parameters) throws Error {
        return yield connection.call (
            STORE, STORE_PATH, STORE, method, parameters, null, DBusCallFlags.NONE, -1, null
        );
    }

    public async void permissions (DBusConnection connection) {
        foreach (unowned var table in TABLES) {
            try {
                var listed = yield store_call (connection, "List", new Variant ("(s)", table));
                foreach (unowned var id in listed.get_child_value (0).get_strv ()) {
                    yield permission (connection, table, id);
                }
            } catch (Error e) {
                debug ("No permissions to carry over in %s: %s", table, e.message);
            }
        }
    }

    private async void permission (DBusConnection connection, string table, string id) throws Error {
        var found = yield store_call (connection, "Lookup", new Variant ("(ss)", table, id));
        var apps = found.get_child_value (0);

        for (int i = 0; i < OLD_IDS.length; i++) {
            var granted = apps.lookup_value (OLD_IDS[i], VariantType.STRING_ARRAY);
            if (granted == null) {
                continue;
            }

            if (apps.lookup_value (NEW_IDS[i], VariantType.STRING_ARRAY) == null) {
                yield store_call (
                    connection, "SetPermission",
                    new Variant ("(sbss^as)", table, false, id, NEW_IDS[i], granted.get_strv ())
                );
            }

            yield store_call (connection, "DeletePermission", new Variant ("(sss)", table, id, OLD_IDS[i]));
        }
    }

    public async void run (DBusConnection connection) {
        mimeapps (Environment.get_user_config_dir (), Environment.get_user_data_dir ());
        notifications ();
        commands ();
        yield permissions (connection);
    }
}
