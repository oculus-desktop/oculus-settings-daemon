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
        public uint64 download_size;
    }

    public string spec_image { get; private set; default = ""; }
    public BootcDeployment? booted { get; private set; default = null; }
    public BootcDeployment? staged { get; private set; default = null; }
    public BootcDeployment? rollback { get; private set; default = null; }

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
     * "No changes in: <image>" means up to date; "Update available for: <image>" (optionally
     * followed by Version:/Digest:/Size: lines) means a newer image is on the registry.
     * TODO(verify): confirm the exact wording against the bootc version shipped in Fedora 45.
     */
    public static CheckInfo parse_check_output (string output) {
        CheckInfo info = { CheckResult.UNKNOWN, "", "", 0 };

        foreach (unowned var raw in output.split ("\n")) {
            var line = raw.strip ();
            var lower = line.down ();

            if (lower.has_prefix ("no changes in")) {
                info.result = CheckResult.UP_TO_DATE;
            } else if (lower.has_prefix ("update available")) {
                info.result = CheckResult.UPDATE_AVAILABLE;
            } else if (lower.has_prefix ("version:")) {
                info.version = line.substring (8).strip ();
            } else if (lower.has_prefix ("digest:")) {
                info.digest = line.substring (7).strip ();
            } else if (lower.has_prefix ("total new layers") && "size:" in lower) {
                // bootc prints three "Size:" lines (total, removed, added layers); the download is the total.
                var pos = lower.last_index_of ("size:") + 5;
                info.download_size = parse_size (line.substring (pos).strip ());
            }
        }

        return info;
    }

    /**
     * Parses g_format_size () output such as "1.2 GB" (decimal units, kB = 1000 bytes), "340.1 MB",
     * "1 byte", "512 bytes" or "1.0 GiB" (binary); returns 0 when unparseable.
     */
    public static uint64 parse_size (string text) {
        var s = text.strip ().up ();
        double number;
        string unit;

        var idx = 0;
        while (idx < s.length && (s[idx].isdigit () || s[idx] == '.')) {
            idx++;
        }

        if (idx == 0) {
            return 0;
        }

        number = double.parse (s.substring (0, idx));
        unit = s.substring (idx).strip ();

        double multiplier = 1;
        switch (unit) {
            case "KB": multiplier = 1000; break;
            case "MB": multiplier = 1000.0 * 1000; break;
            case "GB": multiplier = 1000.0 * 1000 * 1000; break;
            case "TB": multiplier = 1000.0 * 1000 * 1000 * 1000; break;
            case "KIB": multiplier = 1024; break;
            case "MIB": multiplier = 1024.0 * 1024; break;
            case "GIB": multiplier = 1024.0 * 1024 * 1024; break;
            default: break;
        }

        return (uint64) (number * multiplier);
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
