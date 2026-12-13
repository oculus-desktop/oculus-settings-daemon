/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace SettingsDaemon.Utils.LutrisLibrary {
    public const string APP_ID = "net.lutris.Lutris";
    // Gala only matches a sandboxed window to a launcher whose id starts with the sandbox's app id
    public const string DESKTOP_PREFIX = "net.lutris.Lutris.game.";

    public class Game : GLib.Object {
        public int64 id { get; construct; }
        public string name { get; construct; }
        public string slug { get; construct; }
        public string? wm_class { get; construct; }

        public Game (int64 id, string name, string slug, string? wm_class) {
            Object (id: id, name: name, slug: slug, wm_class: wm_class);
        }
    }

    /** Lutris's data directory inside the Flatpak's home. */
    public string data_dir (string home) {
        return Path.build_filename (home, ".var", "app", APP_ID, "data", "lutris");
    }

    /** The `exe` of the `game:` section of a Lutris game configuration. */
    public string? parse_exe (string yaml) {
        bool in_game = false;
        foreach (unowned var line in yaml.split ("\n")) {
            if (!line.has_prefix (" ")) {
                in_game = line.strip () == "game:";
                continue;
            }

            // Direct children only
            if (!in_game || !line.has_prefix ("  exe:")) {
                continue;
            }

            var value = line.substring ("  exe:".length).strip ();
            if (value.length >= 2 && (value.has_prefix ("'") && value.has_suffix ("'")
                                      || value.has_prefix ("\"") && value.has_suffix ("\""))) {
                value = value.substring (1, value.length - 2);
            }

            return value != "" ? value : null;
        }

        return null;
    }

    /**
     * The WM_CLASS Wine gives the windows of a Windows program: its file name in lower case. A "Foo Launcher.exe"
     * starts Foo.exe, which owns the windows. Names many games share identify nothing.
     */
    public string? wm_class_for (string exe) {
        var name = Path.get_basename (exe.replace ("\\", "/")).down ();
        if (!name.has_suffix (".exe")) {
            return null;
        }

        name = name.replace (" launcher.exe", ".exe");
        const string[] SHARED = { "launcher.exe", "game.exe", "start.exe", "setup.exe", "play.exe" };
        return name in SHARED ? null : name;
    }

    private string? config_exe (string home, string config_path) {
        if (config_path == "" || "/" in config_path) {
            return null;
        }

        string[] dirs = {
            Path.build_filename (data_dir (home), "games"),
            Path.build_filename (home, ".var", "app", APP_ID, "config", "lutris", "games")
        };
        foreach (unowned var dir in dirs) {
            try {
                string contents;
                FileUtils.get_contents (Path.build_filename (dir, config_path + ".yml"), out contents);
                return parse_exe (contents);
            } catch (FileError e) {
                debug ("No configuration in %s: %s", dir, e.message);
            }
        }

        return null;
    }

    /** The installed games in Lutris's database, or null when it can't be read right now. */
    public GLib.GenericArray<Game>? installed_games (string home) {
        var games = new GLib.GenericArray<Game> ();
        var path = Path.build_filename (data_dir (home), "pga.db");
        if (!FileUtils.test (path, FileTest.IS_REGULAR)) {
            return games;
        }

        Sqlite.Database db;
        if (Sqlite.Database.open_v2 (path, out db, Sqlite.OPEN_READONLY) != Sqlite.OK) {
            return null;
        }
        db.busy_timeout (1000);

        // Steam games already get their own launchers
        Sqlite.Statement query;
        const string SQL = "SELECT id, name, slug, runner, configpath FROM games "
                           + "WHERE installed = 1 AND IFNULL(runner, '') != 'steam'";
        if (db.prepare_v2 (SQL, -1, out query) != Sqlite.OK) {
            return null;
        }

        int result;
        while ((result = query.step ()) == Sqlite.ROW) {
            var name = (query.column_text (1) ?? "").make_valid ().replace ("\n", " ").replace ("\r", " ").strip ();
            if (name == "") {
                continue;
            }

            string? wm_class = null;
            if (query.column_text (3) == "wine") {
                var exe = config_exe (home, query.column_text (4) ?? "");
                wm_class = exe != null ? wm_class_for (exe) : null;
            }

            games.add (new Game (query.column_int64 (0), name, query.column_text (2) ?? "", wm_class));
        }

        return result == Sqlite.DONE ? games : null;
    }

    public string icon_for (string user_data_dir, string slug) {
        if (slug != "" && !("/" in slug)) {
            var path = Path.build_filename (
                user_data_dir, "icons", "hicolor", "128x128", "apps", "lutris_%s.png".printf (slug)
            );
            if (FileUtils.test (path, FileTest.IS_REGULAR)) {
                return path;
            }
        }

        return APP_ID;
    }

    public string desktop_entry (Game game, string icon) {
        var entry = new KeyFile ();
        unowned var group = KeyFileDesktop.GROUP;
        var id = game.id.to_string ();
        entry.set_string (group, KeyFileDesktop.KEY_TYPE, KeyFileDesktop.TYPE_APPLICATION);
        entry.set_string (group, KeyFileDesktop.KEY_NAME, game.name);
        entry.set_string (group, KeyFileDesktop.KEY_EXEC, "flatpak run %s lutris:rungameid/%s".printf (APP_ID, id));
        entry.set_string (group, KeyFileDesktop.KEY_ICON, icon);
        entry.set_string (group, KeyFileDesktop.KEY_CATEGORIES, "Game;");
        entry.set_boolean (group, KeyFileDesktop.KEY_TERMINAL, false);
        entry.set_boolean (group, GameLaunchers.KEY_PREFERS_DISCRETE_GPU, true);
        if (game.wm_class != null) {
            entry.set_string (group, KeyFileDesktop.KEY_STARTUP_WM_CLASS, game.wm_class);
        }
        return entry.to_data ();
    }

    public void sync_launchers (GLib.GenericArray<Game> games, string user_data_dir) {
        var entries = new GLib.HashTable<string, string> (str_hash, str_equal);
        for (int i = 0; i < games.length; i++) {
            var game = games[i];
            entries[DESKTOP_PREFIX + game.id.to_string () + ".desktop"] =
                desktop_entry (game, icon_for (user_data_dir, game.slug));
        }

        GameLaunchers.sync (entries, DESKTOP_PREFIX, Path.build_filename (user_data_dir, "applications"));
    }
}
