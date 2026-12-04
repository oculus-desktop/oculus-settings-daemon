/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * System update provider for bootc (image-based) systems such as Oculus Desktop.
 * `bootc upgrade` stages the new deployment; it takes effect on the next reboot.
 * This provider intentionally sends no notifications: oculus-update-notifier (os-image)
 * is the single place that tells the user a restart is pending.
 */

public class SettingsDaemon.Backends.Bootc : Object, SystemUpdateProvider {
    private const string BOOTC = "/usr/bin/bootc";
    // Root-published snapshots (os-image oculus-bootc-status-snapshot): bootc itself needs root.
    private const string SNAPSHOT_DIR = "/run/oculus";
    private const string SNAPSHOT_TOOL = "/usr/libexec/oculus-bootc-status-snapshot";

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
                update_details = { { describe (status.staged) }, 0, { UpdateInfo.IMPORTANT } };
                update_state (RESTART_REQUIRED);
                return;
            }

            var check = Utils.BootcStatus.parse_check_output (yield read_check (force));
            settings.set_int64 ("last-refresh-time", new DateTime.now_utc ().to_unix ());

            if (check.result == UPDATE_AVAILABLE) {
                var label = check.version != "" ? check.version : check.digest;
                update_details = { { label != "" ? label : _("Oculus Desktop") }, check.download_size, { UpdateInfo.IMPORTANT } };
                update_state (AVAILABLE);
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
            var launcher = new SubprocessLauncher (STDOUT_PIPE | STDERR_MERGE);
            launcher.setenv ("LC_ALL", "C.UTF-8", true);
            current_process = launcher.spawnv ({ "pkexec", BOOTC, "upgrade" });

            var output = new DataInputStream (current_process.get_stdout_pipe ());
            string? line;
            while ((line = yield output.read_line_async (Priority.DEFAULT, cancellable)) != null) {
                handle_progress_line (line);
            }

            yield current_process.wait_check_async (cancellable);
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
        // Progress bars redraw with carriage returns; keep the last segment.
        var segments = raw.split ("\r");
        var line = segments[segments.length - 1].strip ();
        if (line == "") {
            return;
        }

        var percent = Utils.BootcStatus.parse_progress_percent (line);
        update_state (DOWNLOADING, line, percent >= 0 ? (uint) percent : current_state.percentage, 0);
    }

    private string describe (Utils.BootcDeployment deployment) {
        if (deployment.version != "") {
            return deployment.version;
        }

        return deployment.short_digest != "" ? deployment.short_digest : _("Oculus Desktop");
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
