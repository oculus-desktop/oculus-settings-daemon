/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace SettingsDaemon.Utils.SteamLibrary {
    public const string APP_ID = "com.valvesoftware.Steam";
    public const string DESKTOP_PREFIX = "com.oculusdesktop.steamgame.";

    private const uint64 STATE_FULLY_INSTALLED = 4;
    private const string REDISTRIBUTABLES_ID = "228980";

    public class Game : GLib.Object {
        public string app_id { get; construct; }
        public string name { get; construct; }

        public Game (string app_id, string name) {
            Object (app_id: app_id, name: name);
        }
    }

    /**
     * Valve's KeyValues text format ("key" "value" and "key" { ... }). Returns the values by their path of
     * lower-cased keys joined with '/'. Input that does not parse yields what was read up to that point.
     */
    public GLib.HashTable<string, string> parse_vdf (string text) {
        var values = new GLib.HashTable<string, string> (str_hash, str_equal);
        var path = new GLib.GenericArray<string> ();
        string? key = null;
        int i = 0;

        while (i < text.length) {
            char c = text[i];
            if (c == '"') {
                var token = new StringBuilder ();
                i++;
                while (i < text.length && text[i] != '"') {
                    if (text[i] == '\\' && i + 1 < text.length) {
                        i++;
                        token.append_c (text[i] == 'n' ? '\n' : text[i] == 't' ? '\t' : text[i]);
                    } else {
                        token.append_c (text[i]);
                    }
                    i++;
                }
                i++;

                if (key == null) {
                    key = token.str.down ();
                } else {
                    var full = new StringBuilder ();
                    for (int p = 0; p < path.length; p++) {
                        full.append (path[p]).append_c ('/');
                    }
                    full.append (key);
                    values[full.str] = token.str;
                    key = null;
                }
            } else if (c == '{') {
                path.add (key ?? "");
                key = null;
                i++;
            } else if (c == '}') {
                if (path.length > 0) {
                    path.remove_index (path.length - 1);
                }
                key = null;
                i++;
            } else if (c == '/' && i + 1 < text.length && text[i + 1] == '/') {
                while (i < text.length && text[i] != '\n') {
                    i++;
                }
            } else {
                i++;
            }
        }

        return values;
    }

    private string? read_text (string path) {
        try {
            string contents;
            FileUtils.get_contents (path, out contents);
            return contents.validate () ? contents : contents.make_valid ();
        } catch (FileError e) {
            return null;
        }
    }

    /** Steam's own data directory inside the Flatpak's home, or null before Steam has run. */
    public string? find_root (string home) {
        var base_dir = Path.build_filename (home, ".var", "app", APP_ID);
        string[] candidates = {
            Path.build_filename (base_dir, ".local", "share", "Steam"),
            Path.build_filename (base_dir, "data", "Steam")
        };

        foreach (unowned var candidate in candidates) {
            if (FileUtils.test (Path.build_filename (candidate, "steamapps"), FileTest.IS_DIR)) {
                return candidate;
            }
        }

        return null;
    }

    /**
     * A path as Steam recorded it, on the host. The sandbox's home is the app's own directory (--persist=.), so a
     * library under $HOME is really under ~/.var/app; other drives are mounted at the same path.
     */
    public string host_path (string recorded, string home) {
        var own = Path.build_filename (home, ".var", "app", APP_ID);
        if (recorded.has_prefix (home + "/") && !recorded.has_prefix (own + "/")) {
            var persisted = own + recorded.substring (home.length);
            if (FileUtils.test (persisted, FileTest.EXISTS)) {
                return persisted;
            }
        }

        return recorded;
    }

    /** The steamapps directories of every library, the main one first. */
    public string[] library_dirs (string root, string home) {
        string[] dirs = { Path.build_filename (root, "steamapps") };
        var text = read_text (Path.build_filename (root, "steamapps", "libraryfolders.vdf"));
        if (text == null) {
            return dirs;
        }

        var values = parse_vdf (text);
        for (int index = 0; index < 64; index++) {
            unowned var recorded = values["libraryfolders/%d/path".printf (index)];
            if (recorded == null) {
                continue;
            }

            var dir = Path.build_filename (host_path (recorded, home), "steamapps");
            // The main library is listed too, often through a link
            if (FileUtils.test (dir, FileTest.IS_DIR) && !same_dir (dir, dirs[0])) {
                dirs += dir;
            }
        }

        return dirs;
    }

    private bool same_dir (string a, string b) {
        return Posix.realpath (a) == Posix.realpath (b);
    }

    private bool is_tool (string app_id, string name) {
        return app_id == REDISTRIBUTABLES_ID || name.has_prefix ("Proton ") || name.has_prefix ("Steam Linux Runtime")
               || name == "Proton Experimental" || name == "Steamworks Common Redistributables";
    }

    /** The game an appmanifest_*.acf describes, or null for tools and games that are not fully installed. */
    public Game? parse_manifest (string text) {
        var values = parse_vdf (text);
        unowned var app_id = values["appstate/appid"];
        unowned var name = values["appstate/name"];
        unowned var flags = values["appstate/stateflags"];
        if (app_id == null || name == null || flags == null) {
            return null;
        }

        // The id ends up in a command line and a file name: digits only
        uint64 number;
        if (!uint64.try_parse (app_id, out number) || number.to_string () != app_id) {
            return null;
        }

        var clean_name = name.replace ("\n", " ").replace ("\r", " ").strip ();
        if (clean_name == "" || (uint64.parse (flags) & STATE_FULLY_INSTALLED) == 0 || is_tool (app_id, clean_name)) {
            return null;
        }

        return new Game (app_id, clean_name);
    }

    public GLib.HashTable<string, Game> installed_games (string root, string home) {
        var games = new GLib.HashTable<string, Game> (str_hash, str_equal);

        foreach (unowned var dir in library_dirs (root, home)) {
            try {
                var listing = Dir.open (dir);
                unowned string? entry;
                while ((entry = listing.read_name ()) != null) {
                    if (!entry.has_prefix ("appmanifest_") || !entry.has_suffix (".acf")) {
                        continue;
                    }

                    var text = read_text (Path.build_filename (dir, entry));
                    var game = text != null ? parse_manifest (text) : null;
                    if (game != null) {
                        games[game.app_id] = game;
                    }
                }
            } catch (FileError e) {
                debug ("Can't read %s: %s", dir, e.message);
            }
        }

        return games;
    }

    /** The best icon Steam has for a game: a file path, or Steam's own icon name. */
    public string icon_for (string root, string home, string app_id) {
        var icons = Path.build_filename (home, ".var", "app", APP_ID, ".local", "share", "icons", "hicolor");
        string[] sizes = { "256x256", "128x128", "96x96", "64x64", "48x48", "32x32" };
        foreach (unowned var size in sizes) {
            var path = Path.build_filename (icons, size, "apps", "steam_icon_%s.png".printf (app_id));
            if (FileUtils.test (path, FileTest.IS_REGULAR)) {
                return path;
            }
        }

        var cache = Path.build_filename (root, "appcache", "librarycache");
        try {
            // The icon is the one file named after its SHA-1; the others are cover art
            var listing = Dir.open (Path.build_filename (cache, app_id));
            unowned string? entry;
            while ((entry = listing.read_name ()) != null) {
                if (entry.length == 44 && entry.has_suffix (".jpg")) {
                    return Path.build_filename (cache, app_id, entry);
                }
            }
        } catch (FileError e) {
            debug ("No artwork directory for %s", app_id);
        }

        var flat = Path.build_filename (cache, "%s_icon.jpg".printf (app_id));
        return FileUtils.test (flat, FileTest.IS_REGULAR) ? flat : APP_ID;
    }

    public string desktop_entry (Game game, string icon) {
        var entry = new KeyFile ();
        unowned var group = KeyFileDesktop.GROUP;
        entry.set_string (group, KeyFileDesktop.KEY_TYPE, KeyFileDesktop.TYPE_APPLICATION);
        entry.set_string (group, KeyFileDesktop.KEY_NAME, game.name);
        entry.set_string (group, KeyFileDesktop.KEY_EXEC, "flatpak run %s steam://rungameid/%s".printf (APP_ID, game.app_id));
        entry.set_string (group, KeyFileDesktop.KEY_ICON, icon);
        entry.set_string (group, KeyFileDesktop.KEY_CATEGORIES, "Game;");
        entry.set_boolean (group, KeyFileDesktop.KEY_TERMINAL, false);
        entry.set_string (group, KeyFileDesktop.KEY_STARTUP_WM_CLASS, "steam_app_%s".printf (game.app_id));
        return entry.to_data ();
    }

    /**
     * Make the launchers in applications_dir match `games`. Only files with DESKTOP_PREFIX are ever touched.
     * `root` may be null when there are no games.
     */
    public void sync_launchers (
        GLib.HashTable<string, Game> games, string? root, string home, string applications_dir
    ) {
        DirUtils.create_with_parents (applications_dir, 0755);

        var wanted = new GLib.GenericSet<string> (str_hash, str_equal);
        games.foreach ((app_id, game) => {
            var name = DESKTOP_PREFIX + app_id + ".desktop";
            wanted.add (name);

            var path = Path.build_filename (applications_dir, name);
            var contents = desktop_entry (game, icon_for (root, home, app_id));
            if (read_text (path) != contents) {
                try {
                    FileUtils.set_contents (path, contents);
                } catch (FileError e) {
                    warning ("Can't write %s: %s", path, e.message);
                }
            }
        });

        try {
            var listing = Dir.open (applications_dir);
            string[] stale = {};
            unowned string? entry;
            while ((entry = listing.read_name ()) != null) {
                if (entry.has_prefix (DESKTOP_PREFIX) && entry.has_suffix (".desktop") && !wanted.contains (entry)) {
                    stale += entry;
                }
            }

            foreach (unowned var name in stale) {
                FileUtils.remove (Path.build_filename (applications_dir, name));
            }
        } catch (FileError e) {
            warning ("Can't read %s: %s", applications_dir, e.message);
        }
    }
}
