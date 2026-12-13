/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace SettingsDaemon.Utils.GameLaunchers {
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
