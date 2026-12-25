/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * System update provider for bootc (image-based) systems such as Oculus Desktop.
 * `bootc upgrade` stages the new deployment; it takes effect on the next reboot.
 * This provider intentionally sends no notifications: oculus-update-notifier (os-image)
 * is the single place that tells the user a restart is pending.
 */

public class SettingsDaemon.Backends.Bootc : Object, SystemUpdateProvider {
    // The paths are variables so that tests can put fake programs and snapshots in their place
    internal static string BOOTC = "/usr/bin/bootc";
    internal static string UPGRADE_HELPER = "/usr/libexec/oculus-bootc-upgrade";
    // Gzip + base64 "name evr" lines, written into the image by os-image/Containerfile.
    private const string PACKAGES_LABEL = "org.oculus.packages";
    // Root-published snapshots (os-image oculus-bootc-status-snapshot): bootc itself needs root.
    internal static string SNAPSHOT_DIR = "/run/oculus";
    internal static string SNAPSHOT_TOOL = "/usr/libexec/oculus-bootc-status-snapshot";

    // Apps with services are always installed for everyone
    internal static string APPS_DIR = "/var/lib/flatpak/app";

    private static Settings settings = new GLib.Settings ("io.elementary.settings-daemon.system-update");

    private PkUtils.CurrentState current_state;
    private UpdateDetails update_details;
    private Cancellable cancellable = new Cancellable ();
    private Subprocess? current_process = null;

    construct {
        current_state = { UP_TO_DATE, "", 0, 0 };
        update_details = { {}, 0, {} };
    }

    public async void check_for_updates (bool force, bool notify) throws DBusError, IOError {
        if (SettingsDaemon.Utils.is_running_in_demo_mode () && !force) {
            return;
        }

        if (current_state.state != UP_TO_DATE && current_state.state != AVAILABLE && !force) {
            return;
        }

        update_state (CHECKING, _("Checking for updates"));

        try {
            var status = Utils.BootcStatus.parse (yield read_status ());

            if (status.staged != null) {
                string[] facts = { "version: %s".printf (describe (status.staged)) };
                foreach (var line in yield read_staged_package_diff ()) {
                    facts += line;
                }

                update_details = { facts, 0, { UpdateInfo.IMPORTANT } };
                update_state (RESTART_REQUIRED);
                return;
            }

            var check = Utils.BootcStatus.parse_check_output (yield read_check (force));
            settings.set_int64 ("last-refresh-time", new DateTime.now_utc ().to_unix ());

            if (check.result == UPDATE_AVAILABLE) {
                var label = check.version != "" ? check.version : check.digest;
                string[] facts = { "version: %s".printf (label != "" ? label : _("Oculus Desktop")) };
                if (status.spec_image != "") {
                    facts += "image: %s".printf (status.spec_image);
                }
                if (check.digest != "") {
                    facts += "digest: %s".printf (check.digest);
                }
                facts += "download: %s %u".printf (check.download_size.to_string (), check.added_layers);
                facts += "total: %s %u".printf (check.total_size.to_string (), check.total_layers);
                facts += "removed: %s %u".printf (check.removed_size.to_string (), check.removed_layers);
                foreach (unowned var fact in read_blocked ()) {
                    facts += fact;
                }

                update_details = { facts, check.download_size, { UpdateInfo.IMPORTANT } };
                update_state (AVAILABLE);

                // Changed packages come from a label on the new image; fetched after announcing the
                // update so a slow registry never delays it. Listeners re-read the details on change.
                add_label_package_diff.begin (status.spec_image, check.digest);
            } else {
                update_details = { {}, 0, {} };
                update_state (UP_TO_DATE);
            }
        } catch (Error e) {
            warning ("Failed to check for updates: %s", e.message);
            update_state (UP_TO_DATE);
        }
    }

    public async void update () throws DBusError, IOError {
        if (current_state.state != AVAILABLE) {
            return;
        }

        cancellable.reset ();
        update_state (DOWNLOADING, _("Starting"));

        try {
            // The helper (os-image) adds `--progress-fd`: bootc wants a pipe above fd 2 and pkexec closes
            // those, so it must be set up on the root side. Without it, upgrade with text output only.
            var launcher = new SubprocessLauncher (STDOUT_PIPE | STDERR_MERGE);
            launcher.setenv ("LC_ALL", "C.UTF-8", true);
            current_process = FileUtils.test (UPGRADE_HELPER, FileTest.IS_EXECUTABLE)
                ? launcher.spawnv ({ "pkexec", UPGRADE_HELPER })
                : launcher.spawnv ({ "pkexec", BOOTC, "upgrade" });

            got_structured_progress = false;
            var output = new DataInputStream (current_process.get_stdout_pipe ());
            string? line;
            string last_output = "";
            while ((line = yield output.read_line_async (Priority.DEFAULT, cancellable)) != null) {
                Utils.BootcStatus.ProgressEvent event;
                if (Utils.BootcStatus.parse_progress_event (line, out event)) {
                    got_structured_progress = true;
                    update_state (
                        DOWNLOADING,
                        event.description != "" ? event.description : _("Downloading"),
                        event.percentage,
                        event.bytes_remaining
                    );
                } else if (!line.has_prefix ("{")) {
                    last_output = line.strip () != "" ? line : last_output;
                    if (!got_structured_progress) {
                        handle_progress_line (line);
                    }
                }
            }

            try {
                yield current_process.wait_check_async (cancellable);
            } catch (Error e) {
                if (e is IOError.CANCELLED) {
                    throw e;
                }

                throw new IOError.FAILED ("%s".printf (last_output != "" ? last_output : e.message));
            }
            current_process = null;

            // Staged: it will boot after the next restart. Refresh the snapshot so other readers
            // (notifier, Settings) agree; failure only delays them until the next timer run.
            try {
                yield run_command ({ "pkexec", SNAPSHOT_TOOL, "--force-check" });
            } catch (Error e) {
                debug ("Couldn't refresh bootc snapshot: %s", e.message);
            }

            update_state (RESTART_REQUIRED);
        } catch (Error e) {
            current_process = null;

            if (e is IOError.CANCELLED) {
                debug ("Update was cancelled");
                check_for_updates.begin (true, false);
                return;
            }

            critical ("Failed to stage update: %s", e.message);
            // The helper refuses while installed apps would stop working, and has just listed them
            string[] facts = {};
            foreach (unowned var fact in update_details.packages) {
                if (!fact.has_prefix ("blocked:")) {
                    facts += fact;
                }
            }
            foreach (unowned var fact in read_blocked ()) {
                facts += fact;
            }
            update_details = { facts, update_details.size, update_details.info };
            update_state (ERROR, e.message);
        }
    }

    public void cancel () throws DBusError, IOError {
        cancellable.cancel ();

        if (current_process != null) {
            current_process.force_exit ();
        }
    }

    public async PkUtils.CurrentState get_current_state () throws DBusError, IOError {
        return current_state;
    }

    public async UpdateDetails get_update_details () throws DBusError, IOError {
        return update_details;
    }

    public async int64 get_last_refresh_time () throws DBusError, IOError {
        var last = settings.get_int64 ("last-refresh-time");

        // The root snapshot service also checks in the background; use its stamp when it is newer.
        try {
            var stamp = File.new_for_path (Path.build_filename (SNAPSHOT_DIR, "bootc-check.stamp"));
            var info = stamp.query_info (FileAttribute.TIME_MODIFIED, FileQueryInfoFlags.NONE);
            var modified = info.get_modification_date_time ();
            if (modified != null) {
                last = int64.max (last, modified.to_unix ());
            }
        } catch (Error e) {
            // No stamp yet
        }

        return last;
    }

    private void handle_progress_line (string raw) {
        var line = Utils.BootcStatus.last_segment (raw);
        if (line == "") {
            return;
        }

        var percent = Utils.BootcStatus.parse_progress_percent (line);
        update_state (DOWNLOADING, line, percent >= 0 ? (uint) percent : current_state.percentage, 0);
    }

    private bool got_structured_progress = false;

    /** Exact package changes between the booted and staged deployments. */
    private async string[] read_staged_package_diff () {
        try {
            return Utils.BootcStatus.parse_rpm_ostree_diff (yield run_command ({ "rpm-ostree", "db", "diff" }));
        } catch (Error e) {
            debug ("Couldn't diff staged packages: %s", e.message);
            return {};
        }
    }

    /** Reads the package list label of the new image and diffs it with the installed packages. */
    private async void add_label_package_diff (string image, string digest) {
        if (image == "" || digest == "") {
            return;
        }

        try {
            var config = yield run_command ({ "skopeo", "inspect", "--config", Utils.BootcStatus.pinned_reference (image, digest) });
            var parser = new Json.Parser ();
            parser.load_from_data (config);

            var labels = parser.get_root ().get_object ().get_object_member ("config").get_object_member ("Labels");
            if (!labels.has_member (PACKAGES_LABEL)) {
                return;
            }

            var compressed = Base64.decode (labels.get_string_member (PACKAGES_LABEL));
            var converter = new ZlibDecompressor (ZlibCompressorFormat.GZIP);
            var stream = new ConverterInputStream (new MemoryInputStream.from_data (compressed), converter);
            // A single read can return a partial chunk, so read to the end; the output is NUL-terminated.
            var output = new MemoryOutputStream (null, realloc, free);
            yield output.splice_async (stream, OutputStreamSpliceFlags.CLOSE_TARGET, Priority.DEFAULT, null);
            var incoming = Utils.BootcStatus.parse_package_list ((string) output.steal_data ());
            var installed = Utils.BootcStatus.parse_package_list (
                yield run_command ({ "rpm", "-qa", "--qf", "%{NAME}\\t%{EVR}\\n" })
            );

            // The state may have moved on (downloading, cancelled) while the registry answered.
            if (current_state.state != AVAILABLE) {
                return;
            }

            // Start from the facts already published: an array argument would be freed by the caller
            // before this coroutine resumes.
            string[] all = {};
            foreach (unowned var fact in update_details.packages) {
                if (!fact.has_prefix ("up:") && !fact.has_prefix ("add:") && !fact.has_prefix ("rm:")) {
                    all += fact;
                }
            }
            foreach (var line in Utils.BootcStatus.diff_packages (installed, incoming)) {
                all += line;
            }

            update_details = { all, update_details.size, update_details.info };
            state_changed ();
        } catch (Error e) {
            debug ("Couldn't read package list label: %s", e.message);
        }
    }

    private string describe (Utils.BootcDeployment deployment) {
        if (deployment.version != "") {
            return deployment.version;
        }

        return deployment.short_digest != "" ? deployment.short_digest : _("Oculus Desktop");
    }

    private string[] read_blocked () {
        var contents = read_snapshot ("upgrade-blocked");
        return contents == null ? new string[0] : Utils.BootcStatus.blocked_facts (contents, APPS_DIR);
    }

    private string? read_snapshot (string name) {
        try {
            string contents;
            FileUtils.get_contents (Path.build_filename (SNAPSHOT_DIR, name), out contents);
            return contents;
        } catch (Error e) {
            return null;
        }
    }

    private async string read_status () throws Error {
        var snapshot = read_snapshot ("bootc-status.json");
        if (snapshot != null) {
            return snapshot;
        }

        return yield run_bootc ({ "status", "--format=json" }, false);
    }

    /** `bootc upgrade --check` needs root: use the snapshot unless the user forced a refresh. */
    private async string read_check (bool force) throws Error {
        if (!force) {
            var snapshot = read_snapshot ("bootc-check.txt");
            if (snapshot != null) {
                return snapshot;
            }
        }

        try {
            return yield run_bootc ({ "upgrade", "--check" }, true);
        } catch (Error e) {
            var snapshot = read_snapshot ("bootc-check.txt");
            if (snapshot != null) {
                return snapshot;
            }

            throw e;
        }
    }

    private async string run_command (string[] argv) throws Error {
        var process = new Subprocess.newv (argv, STDOUT_PIPE | STDERR_MERGE);
        string? output;
        yield process.communicate_utf8_async (null, null, out output, null);

        if (!process.get_successful ()) {
            throw new IOError.FAILED ("%s failed: %s".printf (argv[argv.length - 1], output ?? ""));
        }

        return output ?? "";
    }

    /** Runs bootc, through pkexec when it needs root, and returns stdout. */
    private async string run_bootc (string[] args, bool privileged) throws Error {
        string[] argv = {};
        if (privileged) {
            argv += "pkexec";
        }
        argv += BOOTC;
        foreach (var arg in args) {
            argv += arg;
        }

        var process = new Subprocess.newv (argv, STDOUT_PIPE | STDERR_MERGE);
        string? stdout_text;
        yield process.communicate_utf8_async (null, null, out stdout_text, null);

        if (!process.get_successful () && !privileged) {
            // `bootc status` may need root; retry with polkit (allowed for wheel by os-image).
            return yield run_bootc (args, true);
        }

        if (!process.get_successful ()) {
            throw new IOError.FAILED ("bootc %s failed: %s".printf (args[0], stdout_text ?? ""));
        }

        return stdout_text ?? "";
    }

    private void update_state (
        PkUtils.State state,
        string message = "",
        uint percentage = 0,
        uint64 download_size_remaining = 0
    ) {
        current_state = { state, message, percentage, download_size_remaining };
        state_changed ();
    }
}
