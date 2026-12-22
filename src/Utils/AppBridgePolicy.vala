/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * What the app bridge (Backends/AppBridge.vala) lets a sandboxed app do. No D-Bus in here, so the rules can be tested.
 * See docs/adr/0016-sandbox-bridges.md.
 */
namespace SettingsDaemon.Utils.AppBridgePolicy {
    public const string DEFAULT_POLICY_PATH = "/usr/share/oculus/app-bridge.conf";
    public const int MAX_ARGS = 256;
    public const int MAX_ARG_BYTES = 65536;
    public const int MAX_RUNNING_PER_APP = 16;

    public struct AppEntry {
        public string id;
        public string name;
        public string version;
        public string branch;
        public string installation;
    }

    /** Who may ask, and which apps count as launchers (they start games, so they are not games themselves). */
    public class Policy : GLib.Object {
        private string[] callers = {};
        private string[] launchers = {};

        public static Policy load (string path) {
            var policy = new Policy ();
            var key_file = new KeyFile ();
            try {
                key_file.load_from_file (path, KeyFileFlags.NONE);
                policy.callers = list (key_file, "Callers");
                policy.launchers = list (key_file, "Launchers");
            } catch (Error e) {
                // No policy means nobody is allowed
                message ("No app bridge policy at %s: %s", path, e.message);
            }

            return policy;
        }

        private static string[] list (KeyFile key_file, string group) {
            try {
                return key_file.get_string_list (group, "Apps");
            } catch (Error e) {
                return {};
            }
        }

        public bool caller_allowed (string? app_id) {
            return app_id != null && app_id in callers;
        }

        public bool is_launcher (string app_id) {
            return app_id in launchers;
        }
    }

    /** Flatpak's installations: [path, name] pairs, the user's first. */
    public string[] installation_dirs () {
        unowned var system = Environment.get_variable ("FLATPAK_SYSTEM_DIR");
        return {
            Path.build_filename (Environment.get_user_data_dir (), "flatpak"), "user",
            system ?? "/var/lib/flatpak", "system"
        };
    }

    public bool valid_app_id (string app_id) {
        return GLib.Application.id_is_valid (app_id);
    }

    private bool valid_word (string text) {
        if (text == "" || text.length > 64 || text[0] == '-' || text[0] == '.') {
            return false;
        }

        for (int i = 0; i < text.length; i++) {
            char c = text[i];
            if (!(c.isalnum () || c == '_' || c == '-' || c == '.')) {
                return false;
            }
        }

        return true;
    }

    /**
     * The only things a caller may say about which app to start. There is no way to hand over a Flatpak option:
     * these three values are checked as plain words and become `--user`/`--system`, `--arch=` and `--branch=` here.
     *
     * @return null when they are fine, otherwise why not
     */
    public string? check_selection (string arch, string branch, string installation) {
        if (arch != "" && !valid_word (arch)) {
            return "Invalid architecture";
        }

        if (branch != "" && !valid_word (branch)) {
            return "Invalid branch";
        }

        if (installation != "" && installation != "user" && installation != "system") {
            return "Invalid installation";
        }

        return null;
    }

    /** The target app's own arguments. They follow the app ID, so Flatpak never reads them as its options. */
    public string? check_args (string[] args) {
        if (args.length > MAX_ARGS) {
            return "Too many arguments";
        }

        int total = 0;
        foreach (unowned var arg in args) {
            total += arg.length + 1;
            if (!arg.validate ()) {
                return "Arguments must be valid UTF-8";
            }
        }

        return total > MAX_ARG_BYTES ? "Arguments are too long" : null;
    }

    public string[] build_command (string app_id, string arch, string branch, string installation, string[] args) {
        string[] command = { "flatpak", "run" };
        if (installation != "") {
            command += "--" + installation;
        }

        if (arch != "") {
            command += "--arch=" + arch;
        }

        if (branch != "") {
            command += "--branch=" + branch;
        }

        command += app_id;
        foreach (unowned var arg in args) {
            command += arg;
        }

        return command;
    }

    /** The installation (path) that holds the app, or null when it is not installed. */
    public string? installed_in (string app_id, out string installation_name) {
        var dirs = installation_dirs ();
        for (int i = 0; i < dirs.length; i += 2) {
            if (FileUtils.test (Path.build_filename (dirs[i], "app", app_id), FileTest.IS_DIR)) {
                installation_name = dirs[i + 1];
                return dirs[i];
            }
        }

        installation_name = "";
        return null;
    }

    private KeyFile? exported_desktop_entry (string installation_dir, string app_id) {
        var path = Path.build_filename (installation_dir, "exports", "share", "applications", app_id + ".desktop");
        var key_file = new KeyFile ();
        try {
            key_file.load_from_file (path, KeyFileFlags.NONE);
            return key_file;
        } catch (Error e) {
            return null;
        }
    }

    private bool has_game_category (KeyFile desktop_entry) {
        try {
            foreach (unowned var category in desktop_entry.get_string_list ("Desktop Entry", "Categories")) {
                if (category == "Game") {
                    return true;
                }
            }
        } catch (Error e) {
            // No categories
        }

        return false;
    }

    /** Installed, and either a launcher on the policy's list or a game (its own desktop entry says Game). */
    public bool launchable (Policy policy, string app_id) {
        string installation;
        var dir = installed_in (app_id, out installation);
        if (dir == null) {
            return false;
        }

        if (policy.is_launcher (app_id)) {
            return true;
        }

        var entry = exported_desktop_entry (dir, app_id);
        return entry != null && has_game_category (entry);
    }

    /** The name the app's desktop entry shows, or its ID. */
    public string app_name (string app_id) {
        string installation;
        var dir = installed_in (app_id, out installation);
        var entry = dir != null ? exported_desktop_entry (dir, app_id) : null;
        try {
            if (entry != null) {
                return entry.get_locale_string ("Desktop Entry", "Name");
            }
        } catch (Error e) {
            // Keep the ID
        }

        return app_id;
    }

    public AppEntry[] list_apps (Policy policy) {
        AppEntry[] entries = {};
        var dirs = installation_dirs ();
        for (int i = 0; i < dirs.length; i += 2) {
            var apps_dir = Path.build_filename (dirs[i], "app");
            try {
                var dir = Dir.open (apps_dir);
                string? id;
                while ((id = dir.read_name ()) != null) {
                    if (!valid_app_id (id) || !launchable (policy, id)) {
                        continue;
                    }

                    var entry = exported_desktop_entry (dirs[i], id);
                    string name = id;
                    try {
                        if (entry != null) {
                            name = entry.get_locale_string ("Desktop Entry", "Name");
                        }
                    } catch (Error e) {
                        // Keep the ID
                    }

                    string branch = "";
                    var current = Path.build_filename (apps_dir, id, "current");
                    try {
                        // current -> <arch>/<branch>
                        branch = Path.get_basename (FileUtils.read_link (current));
                    } catch (FileError e) {
                        // Not set
                    }

                    entries += AppEntry () { id = id, name = name, version = "", branch = branch, installation = dirs[i + 1] };
                }
            } catch (FileError e) {
                // This installation has no apps
            }
        }

        return entries;
    }

    


    


    


    /**
     * The Steam account that was used last: SteamID64 and the name it shows. Nothing else is read from
     * loginusers.vdf, and no other Steam file is opened.
     */
    public bool steam_account (string home, out string steam_id, out string persona) {
        steam_id = "";
        persona = "";

        var root = SteamLibrary.find_root (home);
        if (root == null) {
            return false;
        }

        string text;
        try {
            FileUtils.get_contents (Path.build_filename (root, "config", "loginusers.vdf"), out text);
        } catch (FileError e) {
            return false;
        }

        var values = SteamLibrary.parse_vdf (text.make_valid ());
        var iter = HashTableIter<string, string> (values);
        string key, value;
        while (iter.next (out key, out value)) {
            // users/<steamid64>/mostrecent
            var parts = key.split ("/");
            if (parts.length != 3 || parts[0] != "users" || parts[2] != "mostrecent" || value != "1") {
                continue;
            }

            if (parts[1].length == 0 || parts[1].length > 20) {
                continue;
            }

            for (int i = 0; i < parts[1].length; i++) {
                if (!parts[1][i].isdigit ()) {
                    return false;
                }
            }

            steam_id = parts[1];
            persona = values["users/%s/personaname".printf (steam_id)] ?? "";
            return true;
        }

        return false;
    }
}
