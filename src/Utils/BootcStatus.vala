/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Parsing of `bootc status --format=json` and `bootc upgrade --check` output.
 * No GUI or D-Bus dependencies so it can be unit tested with fixtures.
 */

public class SettingsDaemon.Utils.BootcDeployment : Object {
    public string image_ref { get; set; default = ""; }
    public string version { get; set; default = ""; }
    public string digest { get; set; default = ""; }

    public string short_digest {
        owned get {
            var d = digest.has_prefix ("sha256:") ? digest.substring (7) : digest;
            return d.length > 12 ? d.substring (0, 12) : d;
        }
    }
}

public class SettingsDaemon.Utils.BootcStatus : Object {
    public enum CheckResult {
        UP_TO_DATE,
        UPDATE_AVAILABLE,
        UNKNOWN
    }

    public struct CheckInfo {
        public CheckResult result;
        public string version;
        public string digest;
        /** Bytes that must be fetched: the layers added relative to the booted image. */
        public uint64 download_size;
        /** Size of the whole new image ("Total new layers"); most of it is already on disk. */
        public uint64 total_size;
        public uint total_layers;
        public uint added_layers;
        public uint removed_layers;
        public uint64 removed_size;
    }

    public struct ProgressEvent {
        public uint percentage;
        public uint64 bytes_remaining;
        public string description;
    }

    public string spec_image { get; private set; default = ""; }
    public BootcDeployment? booted { get; private set; default = null; }
    public BootcDeployment? staged { get; private set; default = null; }
    public BootcDeployment? rollback { get; private set; default = null; }

    /**
     * Facts for the apps holding an update back, from the lines of os-image's oculus-upgrade-check
     * ("<app-id>\t<what is missing>"). An app uninstalled since (no deployment in `apps`, Flatpak's app folder) is
     * left out: the list is only written again at the next check.
     */
    public static string[] blocked_facts (string contents, string apps) {
        string[] facts = {};
        foreach (unowned var line in contents.split ("\n")) {
            var tab = line.index_of_char ('\t');
            if (tab > 0 && FileUtils.test (Path.build_filename (apps, line.substring (0, tab), "current"), FileTest.EXISTS)) {
                facts += "blocked: " + line;
            }
        }
        return facts;
    }

    public static BootcStatus parse (string json) throws Error {
        var parser = new Json.Parser ();
        parser.load_from_data (json);

        var root = parser.get_root ();
        if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
            throw new IOError.INVALID_DATA ("bootc status: unexpected JSON");
        }

        var status = new BootcStatus ();
        var root_obj = root.get_object ();

        if (root_obj.has_member ("spec") && !root_obj.get_null_member ("spec")) {
            var spec = root_obj.get_object_member ("spec");
            if (spec.has_member ("image") && !spec.get_null_member ("image")) {
                status.spec_image = spec.get_object_member ("image").get_string_member_with_default ("image", "");
            }
        }

        if (!root_obj.has_member ("status") || root_obj.get_null_member ("status")) {
            throw new IOError.INVALID_DATA ("bootc status: missing status");
        }

        var st = root_obj.get_object_member ("status");
        status.booted = parse_deployment (st, "booted");
        status.staged = parse_deployment (st, "staged");
        status.rollback = parse_deployment (st, "rollback");

        return status;
    }

    private static BootcDeployment? parse_deployment (Json.Object status, string key) {
        if (!status.has_member (key) || status.get_null_member (key)) {
            return null;
        }

        var entry = status.get_object_member (key);
        var deployment = new BootcDeployment ();

        if (entry.has_member ("image") && !entry.get_null_member ("image")) {
            var image = entry.get_object_member ("image");
            deployment.version = image.get_string_member_with_default ("version", "");
            deployment.digest = image.get_string_member_with_default ("imageDigest", "");

            if (image.has_member ("image") && !image.get_null_member ("image")) {
                deployment.image_ref = image.get_object_member ("image").get_string_member_with_default ("image", "");
            }
        }

        return deployment;
    }

    /**
     * Interprets the text printed by `bootc upgrade --check`.
     * "No changes in: <image>" means up to date; "Update available for: <image>" followed by
     * Version:/Digest: lines and three layer summaries:
     *   Total new layers: 140   Size: 4.5 GB   (the whole new image)
     *   Removed layers:   12    Size: 1.3 GB   (in the booted image, gone from the new one)
     *   Added layers:     12    Size: 1.3 GB   (new to this system: this is what gets downloaded)
     * TODO(verify): confirm that "Added layers" is the download against bootc/ostree-ext source.
     */
    public static CheckInfo parse_check_output (string output) {
        CheckInfo info = { CheckResult.UNKNOWN, "", "", 0, 0, 0, 0, 0, 0 };

        foreach (unowned var raw in output.split ("\n")) {
            var line = normalize_spaces (raw);
            var lower = line.down ();

            if (lower.has_prefix ("no changes in")) {
                info.result = CheckResult.UP_TO_DATE;
            } else if (lower.has_prefix ("update available")) {
                info.result = CheckResult.UPDATE_AVAILABLE;
            } else if (lower.has_prefix ("version:")) {
                info.version = line.substring (8).strip ();
            } else if (lower.has_prefix ("digest:")) {
                info.digest = line.substring (7).strip ();
            } else if (lower.has_prefix ("total new layers")) {
                parse_layer_line (line, out info.total_layers, out info.total_size);
            } else if (lower.has_prefix ("removed layers")) {
                parse_layer_line (line, out info.removed_layers, out info.removed_size);
            } else if (lower.has_prefix ("added layers")) {
                parse_layer_line (line, out info.added_layers, out info.download_size);
            }
        }

        return info;
    }

    /** Parses "Added layers:     12    Size: 1.3 GB" into a count and a byte size. */
    private static void parse_layer_line (string line, out uint count, out uint64 size) {
        count = 0;
        size = 0;

        var colon = line.index_of_char (':');
        if (colon < 0) {
            return;
        }

        var rest = line.substring (colon + 1).strip ();
        count = (uint) uint64.parse (rest);

        var pos = rest.down ().last_index_of ("size:");
        if (pos >= 0) {
            size = parse_size (rest.substring (pos + 5).strip ());
        }
    }

    /** Replaces no-break and other Unicode spaces (bootc prints "4.5\u00a0GB") with plain spaces and strips. */
    public static string normalize_spaces (string text) {
        return text.replace ("\u00a0", " ").replace ("\u202f", " ").replace ("\u2009", " ").strip ();
    }

    /**
     * Parses g_format_size () output such as "1.2 GB" (decimal units, kB = 1000 bytes), "340.1 MB",
     * "1 byte", "512 bytes" or "1.0 GiB" (binary), with plain or no-break spaces.
     * Returns 0 when the text is unparseable or the unit is unknown.
     */
    public static uint64 parse_size (string text) {
        var s = normalize_spaces (text).up ();

        var idx = 0;
        while (idx < s.length && (s[idx].isdigit () || s[idx] == '.')) {
            idx++;
        }

        if (idx == 0) {
            return 0;
        }

        var number = double.parse (s.substring (0, idx));
        var unit = s.substring (idx).strip ();

        double multiplier;
        switch (unit) {
            case "":
            case "B":
            case "BYTE":
            case "BYTES":
                multiplier = 1;
                break;
            case "KB": multiplier = 1000; break;
            case "MB": multiplier = 1000.0 * 1000; break;
            case "GB": multiplier = 1000.0 * 1000 * 1000; break;
            case "TB": multiplier = 1000.0 * 1000 * 1000 * 1000; break;
            case "KIB": multiplier = 1024; break;
            case "MIB": multiplier = 1024.0 * 1024; break;
            case "GIB": multiplier = 1024.0 * 1024 * 1024; break;
            case "TIB": multiplier = 1024.0 * 1024 * 1024 * 1024; break;
            default: return 0;
        }

        return (uint64) (number * multiplier);
    }

    /**
     * Parses one JSON line from `bootc upgrade --progress-fd`. Returns false for events that carry
     * no download progress (Start, ProgressSteps without bytes, malformed lines).
     * TODO(verify): field names (type/bytes/bytesTotal/description) against a real capture.
     */
    public static bool parse_progress_event (string line, out ProgressEvent event) {
        event = { 0, 0, "" };

        try {
            var parser = new Json.Parser ();
            parser.load_from_data (line);

            var root = parser.get_root ();
            if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
                return false;
            }

            var obj = root.get_object ();
            if (obj.get_string_member_with_default ("type", "") != "ProgressBytes") {
                return false;
            }

            var total = (uint64) obj.get_int_member_with_default ("bytesTotal", 0);
            var done = (uint64) obj.get_int_member_with_default ("bytes", 0);
            if (total == 0) {
                return false;
            }

            if (done > total) {
                done = total;
            }

            event.percentage = (uint) (done * 100 / total);
            event.bytes_remaining = total - done;
            event.description = obj.get_string_member_with_default ("description", "");
            return true;
        } catch (Error e) {
            return false;
        }
    }

    /**
     * Builds a registry reference pinned to a digest. skopeo rejects a reference that has both a
     * tag and a digest, so the tag ("os-image:27.0") is dropped; a registry port is kept.
     */
    public static string pinned_reference (string image, string digest) {
        var repository = image;

        var at = repository.index_of_char ('@');
        if (at >= 0) {
            repository = repository.substring (0, at);
        }

        var colon = repository.last_index_of_char (':');
        if (colon > repository.last_index_of_char ('/')) {
            repository = repository.substring (0, colon);
        }

        return "docker://%s@%s".printf (repository, digest);
    }

    /** Parses `rpm -qa --qf '%{NAME}\t%{EVR}\n'` (or a space-separated list) into name → EVR. */
    public static HashTable<string, string> parse_package_list (string text) {
        var packages = new HashTable<string, string> (str_hash, str_equal);

        foreach (unowned var raw in text.split ("\n")) {
            var line = raw.strip ();
            if (line == "" || line.has_prefix ("gpg-pubkey")) {
                continue;
            }

            var parts = line.split_set ("\t ", 2);
            if (parts.length == 2 && parts[0] != "" && parts[1].strip () != "") {
                packages[parts[0]] = parts[1].strip ();
            }
        }

        return packages;
    }

    /**
     * Compares two package sets and returns sorted lines for the UI:
     * "up: name old -> new", "add: name evr", "rm: name evr".
     */
    public static string[] diff_packages (HashTable<string, string> installed, HashTable<string, string> incoming) {
        string[] lines = {};

        var names = new GenericArray<string> ();
        installed.foreach ((k, v) => names.add (k));
        incoming.foreach ((k, v) => {
            if (!installed.contains (k)) {
                names.add (k);
            }
        });
        names.sort (strcmp);

        foreach (unowned var name in names.data) {
            var old_evr = installed[name];
            var new_evr = incoming[name];

            if (old_evr == null) {
                lines += "add: %s %s".printf (name, new_evr);
            } else if (new_evr == null) {
                lines += "rm: %s %s".printf (name, old_evr);
            } else if (old_evr != new_evr) {
                lines += "up: %s %s -> %s".printf (name, old_evr, new_evr);
            }
        }

        return lines;
    }

    /**
     * Parses the default text output of `rpm-ostree db diff` ("Upgraded:", "Added:", "Removed:"
     * sections) into the same "up:/add:/rm:" lines as diff_packages ().
     */
    public static string[] parse_rpm_ostree_diff (string text) {
        string[] lines = {};
        string section = "";

        foreach (unowned var raw in text.split ("\n")) {
            var line = raw.strip ();
            if (line == "Upgraded:" || line == "Downgraded:") {
                section = "up";
            } else if (line == "Added:") {
                section = "add";
            } else if (line == "Removed:") {
                section = "rm";
            } else if (section != "" && raw.has_prefix (" ") && line != "") {
                if (section == "up") {
                    // "name old -> new"
                    lines += "up: %s".printf (line);
                } else {
                    lines += "%s: %s".printf (section, split_nevra (line));
                }
            } else if (!raw.has_prefix (" ")) {
                section = "";
            }
        }

        return lines;
    }

    /** "name-1.2-3.fc45.x86_64" → "name 1.2-3.fc45" */
    private static string split_nevra (string nevra) {
        var s = nevra;
        var dot = s.last_index_of_char ('.');
        if (dot > 0) {
            s = s.substring (0, dot);
        }

        var last = s.last_index_of_char ('-');
        var prev = last > 0 ? s.substring (0, last).last_index_of_char ('-') : -1;
        if (prev < 0) {
            return nevra;
        }

        return "%s %s".printf (s.substring (0, prev), s.substring (prev + 1));
    }

    /**
     * Progress bars redraw with carriage returns: returns the last segment of a line, stripped.
     * "".split () yields an empty array in Vala, so a blank line must not be indexed.
     */
    public static string last_segment (string raw) {
        var segments = raw.split ("\r");
        return segments.length > 0 ? segments[segments.length - 1].strip () : "";
    }

    /** Extracts a percentage (0-100) from a progress line, or -1 if there is none. */
    public static int parse_progress_percent (string line) {
        var end = line.index_of_char ('%');
        if (end < 1) {
            return -1;
        }

        var start = end;
        while (start > 0 && (line[start - 1].isdigit () || line[start - 1] == '.')) {
            start--;
        }

        if (start == end) {
            return -1;
        }

        return ((int) double.parse (line.substring (start, end - start))).clamp (0, 100);
    }
}
