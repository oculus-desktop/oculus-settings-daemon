/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace SettingsDaemon.Utils.GameLaunchers {
    public const string KEY_PREFERS_DISCRETE_GPU = "PrefersNonDefaultGPU";

    /** Whether a desktop entry's command starts Steam, Lutris, or one of their games. */
    public bool starts_game_app (string exec) {
        string[] args;
        try {
            Shell.parse_argv (exec, out args);
        } catch (ShellError e) {
            return false;
        }

        // Skip `env NAME=value ...`
        int first = 0;
        if (first < args.length && Path.get_basename (args[first]) == "env") {
            first++;
            while (first < args.length && "=" in args[first]) {
                first++;
            }
        }

        if (first >= args.length) {
            return false;
        }

        var program = Path.get_basename (args[first]);
        if (program == "steam" || program == "lutris") {
            return true;
        }

        foreach (unowned var arg in args[first:args.length]) {
            if (arg.has_prefix ("steam://") || arg.has_prefix ("lutris:")) {
                return true;
            }

            if (program == "flatpak" && (arg == SteamLibrary.APP_ID || arg == LutrisLibrary.APP_ID)) {
                return true;
            }
        }

        return false;
    }

    /**
     * Ask for the discrete GPU in the launchers that Steam, Lutris or the user made in `directory`. A launcher that
     * already says something about the GPU is left as it is.
     */
    public void prefer_discrete_gpu (string directory) {
        try {
            var listing = Dir.open (directory);
            unowned string? name;
            while ((name = listing.read_name ()) != null) {
                var path = Path.build_filename (directory, name);
                // A link leads to a file that belongs to someone else
                if (name.has_suffix (".desktop") && !FileUtils.test (path, FileTest.IS_SYMLINK)) {
                    mark (path);
                }
            }
        } catch (FileError e) {
            debug ("Can't read %s: %s", directory, e.message);
        }
    }

    private void mark (string path) {
        var entry = new KeyFile ();
        unowned var group = KeyFileDesktop.GROUP;
        try {
            entry.load_from_file (path, KeyFileFlags.KEEP_COMMENTS | KeyFileFlags.KEEP_TRANSLATIONS);
            if (entry.has_key (group, KEY_PREFERS_DISCRETE_GPU)
                || !starts_game_app (entry.get_string (group, KeyFileDesktop.KEY_EXEC))) {
                return;
            }

            entry.set_boolean (group, KEY_PREFERS_DISCRETE_GPU, true);

            // Saving replaces the file: keep its permissions (a launcher on the desktop may be executable)
            Posix.Stat info;
            var has_mode = Posix.stat (path, out info) == 0;
            FileUtils.set_contents (path, entry.to_data ());
            if (has_mode) {
                FileUtils.chmod (path, (int) (info.st_mode & 0777));
            }
        } catch (Error e) {
            debug ("Leaving %s as it is: %s", path, e.message);
        }
    }

    /**
     * Make the launchers in applications_dir match `entries` (file name to contents). Only files whose name starts
     * with `prefix` are ever removed.
     */
    public void sync (GLib.HashTable<string, string> entries, string prefix, string applications_dir) {
        DirUtils.create_with_parents (applications_dir, 0755);

        entries.foreach ((name, contents) => {
            var path = Path.build_filename (applications_dir, name);
            try {
                string current = "";
                if (FileUtils.test (path, FileTest.EXISTS)) {
                    FileUtils.get_contents (path, out current);
                }
                if (current != contents) {
                    FileUtils.set_contents (path, contents);
                }
            } catch (FileError e) {
                warning ("Can't write %s: %s", path, e.message);
            }
        });

        try {
            var listing = Dir.open (applications_dir);
            string[] stale = {};
            unowned string? entry;
            while ((entry = listing.read_name ()) != null) {
                if (entry.has_prefix (prefix) && entry.has_suffix (".desktop") && !entries.contains (entry)) {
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
