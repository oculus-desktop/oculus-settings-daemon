/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Before drives could be flagged for games (System Settings > Disks, "Use For Games"), a game launcher was allowed one
 * folder at a time: a `filesystems=` entry in the launcher's own Flatpak overrides. This finds those folders and the
 * partitions they are on, so that the partition can be flagged instead. The partition is what gets flagged, never the
 * folder, and only a partition that is not the system's. No D-Bus in here, so the rules can be tested.
 */
namespace SettingsDaemon.Utils.GameDriveMigration {
    public const string LAUNCHERS_PATH = "/usr/share/oculus/game-launchers.conf";
    public const string FLAGS_DIR = "/etc/oculus/game-drives.d";
    public const string[] FOLDER_ROOTS = { "/var/mnt/", "/run/media/", "/media/" };

    /** A partition that launchers had a folder on, and the overrides to clean up once it is flagged */
    public class Drive : GLib.Object {
        public string uuid;
        public string device;
        public string mount_point;
        /** app ID -> the override entries (`filesystems=` items) that are on this partition */
        public GLib.HashTable<string, GLib.GenericArray<string>> entries = new GLib.HashTable<string, GLib.GenericArray<string>> (str_hash, str_equal);
        public bool flagged = false;
    }

    public string[] launcher_ids (string path = LAUNCHERS_PATH) {
        string text;
        try {
            FileUtils.get_contents (path, out text);
        } catch (FileError e) {
            return {};
        }

        string[] ids = {};
        foreach (unowned var line in text.split ("\n")) {
            var id = line.strip ();
            if (id != "" && !id.has_prefix ("#")) {
                ids += id;
            }
        }

        return ids;
    }

    private bool safe_path (string path) {
        if (!path.validate () || !Path.is_absolute (path)) {
            return false;
        }

        for (int i = 0; i < path.length; i++) {
            char c = path[i];
            if (c < 0x20 || c == 0x7f || c == ';' || c == ':' || c == '\\') {
                return false;
            }
        }

        return true;
    }

    /**
     * The folders a launcher was given on a drive: the writable `filesystems=` entries of its overrides that are under
     * /var/mnt, /run/media or /media. Each is returned as the entry itself, which is what to take out again.
     */
    public string[] granted_entries (string overrides_file, string[]? roots = null) {
        var key_file = new KeyFile ();
        try {
            key_file.load_from_file (overrides_file, KeyFileFlags.NONE);
        } catch (Error e) {
            return {};
        }

        string value;
        try {
            value = key_file.get_value ("Context", "filesystems");
        } catch (Error e) {
            return {};
        }

        string[] found = {};
        foreach (unowned var entry in value.split (";")) {
            // `!path` denies, `:ro` only reads: neither is a folder to write games to
            if (entry == "" || entry.has_prefix ("!") || entry.has_suffix (":ro")) {
                continue;
            }

            var path = entry;
            if (path.has_suffix (":rw")) {
                path = path.substring (0, path.length - 3);
            } else if (path.has_suffix (":create")) {
                path = path.substring (0, path.length - 7);
            }

            if (!safe_path (path)) {
                continue;
            }

            foreach (unowned var root in (roots ?? FOLDER_ROOTS)) {
                if (path.has_prefix (root)) {
                    found += entry;
                    break;
                }
            }
        }

        return found;
    }

    /** Takes entries out of the app's overrides again, keeping everything else. */
    public bool revoke_entries (string overrides_file, string[] entries) throws Error {
        var key_file = new KeyFile ();
        key_file.load_from_file (overrides_file, KeyFileFlags.KEEP_COMMENTS);
        var kept = new GLib.StrvBuilder ();
        bool changed = false;
        string current;
        try {
            current = key_file.get_value ("Context", "filesystems");
        } catch (KeyFileError e) {
            // Nothing is allowed any more
            return false;
        }

        foreach (unowned var entry in current.split (";")) {
            if (entry == "") {
                continue;
            }

            if (entry in entries) {
                changed = true;
            } else {
                kept.add (entry);
            }
        }

        if (!changed) {
            return false;
        }

        var left = kept.end ();
        if (left.length == 0) {
            key_file.remove_key ("Context", "filesystems");
        } else {
            key_file.set_value ("Context", "filesystems", string.joinv (";", left) + ";");
        }

        key_file.save_to_file (overrides_file);
        return true;
    }

    /** The mount that holds a path: its mount point and its source device, from /proc/self/mountinfo. */
    public bool mount_of (string path, string mountinfo, out string mount_point, out string source) {
        mount_point = "";
        source = "";
        foreach (unowned var line in mountinfo.split ("\n")) {
            var fields = line.split (" ");
            int dash = -1;
            for (int i = 6; i < fields.length; i++) {
                if (fields[i] == "-") {
                    dash = i;
                    break;
                }
            }

            if (dash < 0 || dash + 2 >= fields.length) {
                continue;
            }

            var point = unescape (fields[4]);
            var prefix = point.has_suffix ("/") ? point : point + "/";
            if ((path == point || path.has_prefix (prefix)) && point.length > mount_point.length) {
                mount_point = point;
                source = fields[dash + 2];
            }
        }

        return mount_point != "";
    }

    private string unescape (string field) {
        var out = new StringBuilder ();
        for (int i = 0; i < field.length; i++) {
            if (field[i] == '\\' && i + 3 < field.length && field[i + 1].isdigit () && field[i + 2].isdigit () && field[i + 3].isdigit ()) {
                out.append_c ((char) (((field[i + 1] - '0') << 6) | ((field[i + 2] - '0') << 3) | (field[i + 3] - '0')));
                i += 3;
            } else {
                out.append_c (field[i]);
            }
        }

        return out.str;
    }

    /** The UUID of the filesystem on a device, through /dev/disk/by-uuid; "" when it has none. */
    public string uuid_of (string device, string by_uuid_dir = "/dev/disk/by-uuid") {
        var real = Posix.realpath (device);
        if (real == null) {
            return "";
        }

        try {
            var dir = Dir.open (by_uuid_dir);
            unowned string? name;
            while ((name = dir.read_name ()) != null) {
                var target = Posix.realpath (Path.build_filename (by_uuid_dir, name));
                if (target != null && target == real) {
                    return name;
                }
            }
        } catch (FileError e) {
            // No such directory: nothing has a UUID
        }

        return "";
    }

    /** Whether a mount point is the system's own: the root, the boot partitions, /var, home folders. */
    public bool is_system_mount (string mount_point) {
        string[] exact = { "/", "/boot", "/boot/efi", "/efi", "/sysroot", "/var", "/etc", "/usr", "/home", "/var/home" };
        return mount_point in exact || mount_point.has_prefix ("/var/home/") || mount_point.has_prefix ("/home/");
    }

    /**
     * The partitions the user's launchers have folders on, ready to flag. Folders on the system volume (a plain folder
     * under /var/mnt that is no mount of its own) are left out, and so is anything that is not a real partition with a
     * UUID. A partition that is flagged already comes back with `flagged` set, for the overrides to be cleaned up.
     */
    public GLib.GenericArray<Drive> find (string overrides_dir, string[] launchers, string mountinfo,
                                          string flags_dir = FLAGS_DIR, string by_uuid_dir = "/dev/disk/by-uuid",
                                          string[]? roots = null) {
        var drives = new GLib.HashTable<string, Drive> (str_hash, str_equal);
        var order = new GLib.GenericArray<Drive> ();
        foreach (unowned var app_id in launchers) {
            foreach (unowned var entry in granted_entries (Path.build_filename (overrides_dir, app_id), roots)) {
                var path = entry;
                if (path.has_suffix (":rw")) {
                    path = path.substring (0, path.length - 3);
                } else if (path.has_suffix (":create")) {
                    path = path.substring (0, path.length - 7);
                }

                var real = Posix.realpath (path);
                string mount_point = "";
                string source = "";
                if (real == null || !mount_of (real, mountinfo, out mount_point, out source) || is_system_mount (mount_point)) {
                    continue;
                }

                var uuid = uuid_of (source, by_uuid_dir);
                if (uuid == "" || uuid.contains ("/")) {
                    continue;
                }

                var drive = drives[uuid];
                if (drive == null) {
                    drive = new Drive () { uuid = uuid, device = Posix.realpath (source) ?? source, mount_point = mount_point };
                    drive.flagged = FileUtils.test (Path.build_filename (flags_dir, uuid), FileTest.EXISTS);
                    drives[uuid] = drive;
                    order.add (drive);
                }

                var list = drive.entries[app_id];
                if (list == null) {
                    list = new GLib.GenericArray<string> ();
                    drive.entries[app_id] = list;
                }

                list.add (entry);
            }
        }

        return order;
    }

    /** Takes a partition's folders out of the overrides of every launcher that had one on it. */
    public void clean_up (string overrides_dir, Drive drive) {
        var iter = HashTableIter<string, GLib.GenericArray<string>> (drive.entries);
        string app_id;
        GLib.GenericArray<string> entries;
        while (iter.next (out app_id, out entries)) {
            try {
                revoke_entries (Path.build_filename (overrides_dir, app_id), entries.data);
            } catch (Error e) {
                warning ("Could not update the overrides of %s: %s", app_id, e.message);
            }
        }
    }
}
