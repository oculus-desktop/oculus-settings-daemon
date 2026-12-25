/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon;

namespace DaemonTests {
    private const string DIGEST = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

    private void check (Backends.SystemUpdateProvider provider, bool force = false) {
        bool done = false;
        provider.check_for_updates.begin (force, false, (obj, res) => {
            try {
                provider.check_for_updates.end (res);
            } catch (Error e) {
                error (e.message);
            }
            done = true;
        });
        wait_until (() => done, "the check");
    }

    private void install (Backends.SystemUpdateProvider provider) {
        bool done = false;
        provider.update.begin ((obj, res) => {
            try {
                provider.update.end (res);
            } catch (Error e) {
                error (e.message);
            }
            done = true;
        });
        wait_until (() => done, "the update");
    }

    private PkUtils.CurrentState state_of (Backends.SystemUpdateProvider provider) {
        PkUtils.CurrentState state = { UP_TO_DATE, "", 0, 0 };
        bool done = false;
        provider.get_current_state.begin ((obj, res) => {
            try {
                state = provider.get_current_state.end (res);
            } catch (Error e) {
                error (e.message);
            }
            done = true;
        });
        wait_until (() => done, "the state");
        return state;
    }

    private Backends.SystemUpdateProvider.UpdateDetails details_of (Backends.SystemUpdateProvider provider) {
        Backends.SystemUpdateProvider.UpdateDetails details = { {}, 0, {} };
        bool done = false;
        provider.get_update_details.begin ((obj, res) => {
            try {
                details = provider.get_update_details.end (res);
            } catch (Error e) {
                error (e.message);
            }
            done = true;
        });
        wait_until (() => done, "the details");
        return details;
    }

    private int64 refreshed (Backends.SystemUpdateProvider provider) {
        int64 time = -1;
        provider.get_last_refresh_time.begin ((obj, res) => {
            try {
                time = provider.get_last_refresh_time.end (res);
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => time >= 0, "the time");
        return time;
    }

    private string fixture (string name) {
        return slurp (Path.build_filename (source_dir, "test", "fixtures", name));
    }

    /** A machine with fake bootc tools and an empty snapshot directory. */
    private void bootc_machine () {
        Utils.proc_cmdline_path = path_in ("cmdline");
        put (path_in ("cmdline"), "quiet\n");
        DirUtils.create_with_parents (path_in ("run"), 0755);
        string[] snapshots = { "bootc-status.json", "bootc-check.txt", "bootc-check.stamp", "upgrade-blocked" };
        foreach (unowned var name in snapshots) {
            FileUtils.remove (path_in ("run/" + name));
        }
        FileUtils.remove (path_in ("calls"));

        Backends.Bootc.SNAPSHOT_DIR = path_in ("run");
        Backends.Bootc.APPS_DIR = path_in ("apps");
        Backends.Bootc.UPGRADE_HELPER = path_in ("bin/oculus-bootc-upgrade");
        Backends.Bootc.SNAPSHOT_TOOL = path_in ("bin/snapshot-tool");
        FileUtils.remove (Backends.Bootc.UPGRADE_HELPER);
        fake_program ("pkexec", "echo \"pkexec $@\" >> '%s'\nPRIVILEGED=1 exec \"$@\"".printf (path_in ("calls")));
        Backends.Bootc.BOOTC = fake_program ("bootc", "exit 1");
        fake_program ("snapshot-tool", "echo \"snapshot $@\" >> '%s'".printf (path_in ("calls")));
        fake_program ("rpm-ostree", "exit 1");
        fake_program ("skopeo", "exit 1");
        fake_program ("rpm", "printf 'bash\\t5.2-1\\nold\\t1-1\\n'");
    }

    private void test_bootc_staged () {
        bootc_machine ();
        put (path_in ("run/bootc-status.json"), fixture ("status-staged-with-rollback.json"));
        fake_program ("rpm-ostree", "printf 'Upgraded:\\n  bash 5.2-1 -> 5.3-1\\n'");

        var provider = new Backends.Bootc ();
        int changes = 0;
        provider.state_changed.connect (() => changes++);
        check (provider);
        assert_true (state_of (provider).state == RESTART_REQUIRED);
        assert_cmpint (changes, CompareOperator.EQ, 2);
        var details = details_of (provider);
        assert_cmpstr (details.packages[0], CompareOperator.EQ, "version: 45.20261203.0");
        assert_cmpint (details.packages.length, CompareOperator.EQ, 2);
        assert_true ("bash" in details.packages[1]);

        // Nothing to check until the restart, unless asked to
        check (provider);
        assert_cmpint (changes, CompareOperator.EQ, 2);
        fake_program ("rpm-ostree", "exit 1");
        check (provider, true);
        assert_cmpint (details_of (provider).packages.length, CompareOperator.EQ, 1);
        // And nothing to download
        install (provider);
        assert_true (state_of (provider).state == RESTART_REQUIRED);
    }

    private void test_bootc_available () {
        bootc_machine ();
        put (path_in ("run/bootc-status.json"), fixture ("status-up-to-date.json"));
        put (path_in ("run/bootc-check.txt"), fixture ("check-update-available.txt"));
        put (path_in ("run/upgrade-blocked"), "org.example.Held\tneeds 27\norg.example.Gone\tneeds 27\n");
        DirUtils.create_with_parents (path_in ("apps/org.example.Held/current"), 0755);

        // The new image's package list: gzip, then base64, in an image label
        var list = "bash 5.3-1\nfresh 1-1\n";
        string label = "";
        try {
            var out_stream = new MemoryOutputStream.resizable ();
            var zip = new ConverterOutputStream (out_stream, new ZlibCompressor (ZlibCompressorFormat.GZIP, -1));
            zip.write_all (list.data, null);
            zip.close ();
            var bytes = out_stream.steal_as_bytes ();
            label = Base64.encode (bytes.get_data ());
        } catch (Error e) {
            error (e.message);
        }
        put (path_in ("config.json"), "{\"config\":{\"Labels\":{\"org.oculus.packages\":\"%s\"}}}".printf (label));
        fake_program ("skopeo", "echo \"skopeo $@\" >> '%s'\ncat '%s'".printf (path_in ("calls"), path_in ("config.json")));

        var provider = new Backends.Bootc ();
        var before = new DateTime.now_utc ().to_unix ();
        check (provider);
        var state = state_of (provider);
        assert_true (state.state == AVAILABLE);
        wait_until (() => "add: fresh 1-1" in details_of (provider).packages, "the package changes");
        var details = details_of (provider);
        string all = string.joinv ("\n", details.packages);
        assert_true ("version: 45.20261203.0" in all);
        assert_true ("image: ghcr.io/oculus-desktop/os-image:latest" in all);
        assert_true ("digest: " + DIGEST in all);
        assert_true ("removed: 1300000000 12" in all);
        assert_true ("blocked: org.example.Held\tneeds 27" in all);
        assert_false ("org.example.Gone" in all);
        assert_true ("up: bash 5.2-1 -> 5.3-1" in all);
        assert_true ("rm: old 1-1" in all);
        assert_cmpint64 ((int64) details.size, CompareOperator.EQ, 1300000000);
        assert_true ("docker://ghcr.io/oculus-desktop/os-image@" + DIGEST in slurp (path_in ("calls")));

        assert_true (refreshed (provider) >= before);
        // The root service's own check counts when it is newer
        put (path_in ("run/bootc-check.stamp"), "");
        try {
            File.new_for_path (path_in ("run/bootc-check.stamp")).set_attribute_uint64 (
                FileAttribute.TIME_MODIFIED, (uint64) before + 1000, FileQueryInfoFlags.NONE);
        } catch (Error e) {
            error (e.message);
        }
        assert_true (refreshed (provider) == before + 1000);
    }

    private void test_bootc_without_label () {
        bootc_machine ();
        put (path_in ("run/bootc-status.json"), fixture ("status-up-to-date.json"));
        put (path_in ("run/bootc-check.txt"), fixture ("check-update-available.txt"));
        string[] configs = { "{\"config\":{\"Labels\":{}}}", "not json" };
        foreach (unowned var config in configs) {
            put (path_in ("config.json"), config);
            fake_program ("skopeo", "cat '%s'".printf (path_in ("config.json")));
            var provider = new Backends.Bootc ();
            check (provider);
            run_for (300);
            assert_true (state_of (provider).state == AVAILABLE);
            var details = details_of (provider);
            foreach (unowned var fact in details.packages) {
                assert_false (fact.has_prefix ("up:"));
                assert_false (fact.has_prefix ("add:"));
            }
        }
    }

    private void test_bootc_without_snapshots () {
        bootc_machine ();
        put (path_in ("status.json"), fixture ("status-up-to-date.json"));
        put (path_in ("check.txt"), fixture ("check-up-to-date.txt"));
        // bootc needs root: it refuses without pkexec
        fake_program ("bootc", ("[ -n \"$PRIVILEGED\" ] || exit 1\n"
                                + "case $1 in status) cat '%s';; upgrade) cat '%s';; esac").printf (path_in ("status.json"), path_in ("check.txt")));

        var provider = new Backends.Bootc ();
        check (provider);
        assert_true (state_of (provider).state == UP_TO_DATE);
        assert_cmpint (details_of (provider).packages.length, CompareOperator.EQ, 0);
        assert_true ("pkexec %s status --format=json".printf (Backends.Bootc.BOOTC) in slurp (path_in ("calls")));
        assert_true ("upgrade --check" in slurp (path_in ("calls")));

        // A forced check that fails falls back on the last snapshot
        put (path_in ("run/bootc-status.json"), fixture ("status-up-to-date.json"));
        put (path_in ("run/bootc-check.txt"), fixture ("check-update-available.txt"));
        fake_program ("bootc", "echo no network; exit 1");
        check (provider, true);
        assert_true (state_of (provider).state == AVAILABLE);

        // With nothing to fall back on the check fails quietly
        FileUtils.remove (path_in ("run/bootc-check.txt"));
        check (provider, true);
        assert_true (state_of (provider).state == UP_TO_DATE);

        // A live session is not checked unless asked
        put (path_in ("cmdline"), "rd.live.image\n");
        int changes = 0;
        provider.state_changed.connect (() => changes++);
        check (provider);
        assert_cmpint (changes, CompareOperator.EQ, 0);
    }

    private Backends.Bootc available_provider () {
        bootc_machine ();
        put (path_in ("run/bootc-status.json"), fixture ("status-up-to-date.json"));
        put (path_in ("run/bootc-check.txt"), fixture ("check-update-available.txt"));
        var provider = new Backends.Bootc ();
        check (provider);
        assert_true (state_of (provider).state == AVAILABLE);
        return provider;
    }

    private void test_bootc_update () {
        var provider = available_provider ();
        fake_program ("oculus-bootc-upgrade", """echo 'text before'
echo '{"type":"ProgressBytes","bytesTotal":200,"bytes":50,"description":"Fetching layers"}'
echo '{"type":"Other"}'
echo ''
echo '{"type":"ProgressBytes","bytesTotal":200,"bytes":200}'""");

        string[] seen = {};
        provider.state_changed.connect (() => {
            var state = state_of (provider);
            seen += "%d %s %u %s".printf (state.state, state.status, state.percentage, state.download_size_remaining.to_string ());
        });
        install (provider);
        assert_true (state_of (provider).state == RESTART_REQUIRED);
        assert_true ("%d Starting 0 0".printf (PkUtils.State.DOWNLOADING) in seen);
        assert_true ("%d text before 0 0".printf (PkUtils.State.DOWNLOADING) in seen);
        assert_true ("%d Fetching layers 25 150".printf (PkUtils.State.DOWNLOADING) in seen);
        assert_true ("%d Downloading 100 0".printf (PkUtils.State.DOWNLOADING) in seen);
        var calls = slurp (path_in ("calls"));
        assert_true ("pkexec " + Backends.Bootc.UPGRADE_HELPER in calls);
        assert_true ("snapshot --force-check" in calls);
    }

    private void test_bootc_update_without_helper () {
        var provider = available_provider ();
        fake_program ("bootc", "printf 'Fetching\\r  40%% done\\n'; echo 'Deploying'");
        // A snapshot tool that fails only delays other readers
        fake_program ("snapshot-tool", "exit 1");
        uint[] percentages = {};
        string[] messages = {};
        provider.state_changed.connect (() => {
            var state = state_of (provider);
            percentages += state.percentage;
            messages += state.status;
        });
        install (provider);
        assert_true (state_of (provider).state == RESTART_REQUIRED);
        assert_true ("40% done" in messages);
        // A line without a figure keeps the last one
        assert_cmpstr (messages[2], CompareOperator.EQ, "Deploying");
        assert_cmpint64 ((int64) percentages[2], CompareOperator.EQ, 40);
        assert_true ("%s upgrade".printf (Backends.Bootc.BOOTC) in slurp (path_in ("calls")));
    }

    private void test_bootc_update_refused () {
        var provider = available_provider ();
        fake_program ("oculus-bootc-upgrade", "printf 'org.example.Held\\tneeds 27\\n' > '%s'\necho 'apps would stop working'\nexit 1"
                      .printf (path_in ("run/upgrade-blocked")));
        DirUtils.create_with_parents (path_in ("apps/org.example.Held/current"), 0755);
        var before = details_of (provider).packages.length;
        install (provider);
        var state = state_of (provider);
        assert_true (state.state == ERROR);
        assert_cmpstr (state.status, CompareOperator.EQ, "apps would stop working");
        var packages = details_of (provider).packages;
        assert_cmpint (packages.length, CompareOperator.EQ, before + 1);
        assert_cmpstr (packages[before], CompareOperator.EQ, "blocked: org.example.Held\tneeds 27");

        // Without any output the exit status is the message
        var silent = available_provider ();
        fake_program ("oculus-bootc-upgrade", "exit 3");
        install (silent);
        assert_true (state_of (silent).state == ERROR);
        assert_cmpstr (state_of (silent).status, CompareOperator.NE, "");
    }

    private void test_bootc_cancel () {
        var provider = available_provider ();
        fake_program ("oculus-bootc-upgrade", "echo started\nexec sleep 30");
        bool done = false;
        provider.update.begin ((obj, res) => done = true);
        wait_until (() => state_of (provider).status == "started", "the download");
        try {
            provider.cancel ();
        } catch (Error e) {
            error (e.message);
        }
        // Cancelling goes back to what a new check finds
        wait_until (() => done && state_of (provider).state == AVAILABLE, "the state after cancelling");
    }

    private const string TARGET_PATH = "/org/freedesktop/sysupdate1/target/host";
    private const string MANAGER_PATH = "/org/freedesktop/sysupdate1";
    private const string JOB_PATH = "/org/freedesktop/sysupdate1/job/_1";

    [DBus (name = "org.freedesktop.sysupdate1.Manager")]
    public class FakeSysupdateManager : Object {
        public signal void job_removed (uint64 job_id, ObjectPath path, int status);
    }

    [DBus (name = "org.freedesktop.sysupdate1.Job")]
    public class FakeSysupdateJob : Object {
        private uint _progress = 0;
        public uint progress { get { return _progress; } }
        [DBus (visible = false)]
        public FakeSysupdateManager manager;
        [DBus (visible = false)]
        public bool cancelled = false;

        public void cancel () throws DBusError, IOError {
            cancelled = true;
            manager.job_removed (1, new ObjectPath (JOB_PATH), -Posix.ECANCELED);
        }

        [DBus (visible = false)]
        public void advance (uint value) {
            _progress = value;
            bus.changed (JOB_PATH, "org.freedesktop.sysupdate1.Job", "Progress", new Variant.uint32 (value));
        }
    }

    [DBus (name = "org.freedesktop.sysupdate1.Target")]
    public class FakeSysupdateTarget : Object {
        [DBus (visible = false)]
        public string? new_version = "";
        [DBus (visible = false)]
        public string? installed_version = "";
        /** The status the job ends with, or null to leave it running */
        [DBus (visible = false)]
        public int job_status = 0;
        [DBus (visible = false)]
        public bool job_ends = true;
        [DBus (visible = false)]
        internal string[] requested = {};
        [DBus (visible = false)]
        public FakeSysupdateJob job;

        public string check_new () throws DBusError, IOError {
            if (new_version == null) {
                throw new IOError.FAILED ("no network");
            }
            return new_version;
        }

        public string get_version () throws DBusError, IOError {
            if (installed_version == null) {
                throw new IOError.FAILED ("no version");
            }
            return installed_version;
        }

        public void update (string version, uint64 flags, out string used, out uint64 job_id, out ObjectPath job_path)
        throws DBusError, IOError {
            requested += version;
            used = "2";
            job_id = 1;
            job_path = new ObjectPath (JOB_PATH);
            bus.later (300, () => {
                job.advance (60);
                return Source.REMOVE;
            });
            if (job_ends) {
                bus.later (600, () => {
                    job.manager.job_removed (1, new ObjectPath (JOB_PATH), job_status);
                    return Source.REMOVE;
                });
            }
        }
    }

    private void test_sysupdate () {
        var notifications = fake_notifications ();
        // Failures are reported through the daemon's application
        var app = TestApplication.create ();
        GLib.Application.set_default (app);
        var manager = new FakeSysupdateManager ();
        var job = new FakeSysupdateJob () { manager = manager };
        var target = new FakeSysupdateTarget () { job = job };
        bus.run (() => {
            bus.connection.register_object (MANAGER_PATH, manager);
            bus.connection.register_object (TARGET_PATH, target);
            bus.connection.register_object (JOB_PATH, job);
        });
        bus.own ("org.freedesktop.sysupdate1");
        Utils.proc_cmdline_path = path_in ("cmdline");
        put (path_in ("cmdline"), "mount.usr=dissect\n");

        var provider = new Backends.SystemDSystemUpdate ();
        assert_cmpint64 ((int64) refreshed (provider), CompareOperator.EQ, 0);

        // A check that fails is up to date
        target.new_version = null;
        check (provider);
        assert_true (state_of (provider).state == UP_TO_DATE);

        // Nothing newer and no way to tell what is installed
        target.new_version = "";
        target.installed_version = null;
        check (provider);
        assert_true (state_of (provider).state == UP_TO_DATE);

        // Cancelling and updating do nothing with nothing to update
        install (provider);
        try {
            provider.cancel ();
        } catch (Error e) {
            error (e.message);
        }
        assert_cmpint (target.requested.length, CompareOperator.EQ, 0);

        // Installed but not booted
        target.installed_version = "999";
        check (provider);
        assert_true (state_of (provider).state == RESTART_REQUIRED);

        target.new_version = "1000";
        check (provider, true);
        assert_true (state_of (provider).state == AVAILABLE);
        assert_cmpstr (details_of (provider).packages[0], CompareOperator.EQ, "1000");

        string[] seen = {};
        provider.state_changed.connect (() => {
            var state = state_of (provider);
            seen += "%s %u".printf (state.status, state.percentage);
        });
        install (provider);
        assert_true (state_of (provider).state == RESTART_REQUIRED);
        assert_cmpstr (target.requested[0], CompareOperator.EQ, "");
        assert_true ("Preparing update 0" in seen);
        assert_true ("Starting update 0" in seen);
        assert_true ("Downloading new image 60" in seen);

        target.job_status = 4;
        check (provider, true);
        install (provider);
        assert_true (state_of (provider).state == ERROR);
        assert_cmpstr (state_of (provider).status, CompareOperator.EQ, "Job failed with exit code: 4");
        wait_until (() => notifications.find ("System updates couldn't be installed") != null, "the failure notice");

        target.job_ends = false;
        check (provider, true);
        bool done = false;
        provider.update.begin ((obj, res) => done = true);
        wait_until (() => state_of (provider).percentage == 60, "the download");
        try {
            provider.cancel ();
        } catch (Error e) {
            error (e.message);
        }
        wait_until (() => done, "the cancellation");
        assert_true (job.cancelled);
        assert_true (state_of (provider).state == ERROR);

        bus.release ("org.freedesktop.sysupdate1");
    }

    private void test_system_update () {
        Utils.proc_cmdline_path = path_in ("cmdline");
        Utils.ostree_booted_path = path_in ("ostree-booted");
        put (path_in ("cmdline"), "quiet\n");
        FileUtils.remove (path_in ("ostree-booted"));

        // Neither image kind: every call says so
        var none = new Backends.SystemUpdate ();
        int refused = 0;
        AsyncReadyCallback count = (obj, res) => {
            var task = (SettingsDaemon.Backends.SystemUpdate) obj;
            assert_true (task == none);
            refused++;
        };
        none.check_for_updates.begin (false, false, (obj, res) => {
            try {
                none.check_for_updates.end (res);
            } catch (Error e) {
                assert_true (e is IOError.NOT_SUPPORTED);
                refused++;
            }
        });
        none.update.begin ((obj, res) => {
            try {
                none.update.end (res);
            } catch (Error e) {
                refused++;
            }
        });
        none.get_current_state.begin ((obj, res) => {
            try {
                none.get_current_state.end (res);
            } catch (Error e) {
                refused++;
            }
        });
        none.get_update_details.begin ((obj, res) => {
            try {
                none.get_update_details.end (res);
            } catch (Error e) {
                refused++;
            }
        });
        none.get_last_refresh_time.begin ((obj, res) => {
            try {
                none.get_last_refresh_time.end (res);
            } catch (Error e) {
                refused++;
            }
        });
        try {
            none.cancel ();
        } catch (Error e) {
            refused++;
        }
        wait_until (() => refused == 6, "the refusals");

        // On a bootc system the calls reach the provider
        bootc_machine ();
        put (path_in ("ostree-booted"), "");
        put (path_in ("run/bootc-status.json"), fixture ("status-up-to-date.json"));
        put (path_in ("run/bootc-check.txt"), fixture ("check-update-available.txt"));
        var update = new Backends.SystemUpdate ();
        int changes = 0;
        update.state_changed.connect (() => changes++);
        int answered = 0;
        update.check_for_updates.begin (false, false, (obj, res) => answered++);
        wait_until (() => answered == 1, "the check");
        assert_cmpint (changes, CompareOperator.EQ, 2);
        update.get_current_state.begin ((obj, res) => {
            try {
                assert_cmpint (update.get_current_state.end (res).state, CompareOperator.EQ, PkUtils.State.AVAILABLE);
                answered++;
            } catch (Error e) {
                error (e.message);
            }
        });
        update.get_update_details.begin ((obj, res) => {
            try {
                assert_cmpint64 ((int64) (update.get_update_details.end (res).size), CompareOperator.EQ, 1300000000);
                answered++;
            } catch (Error e) {
                error (e.message);
            }
        });
        update.get_last_refresh_time.begin ((obj, res) => {
            try {
                assert_cmpint64 ((int64) update.get_last_refresh_time.end (res), CompareOperator.GT, 0);
                answered++;
            } catch (Error e) {
                error (e.message);
            }
        });
        fake_program ("oculus-bootc-upgrade", "exit 0");
        update.update.begin ((obj, res) => answered++);
        wait_until (() => answered == 5, "the answers");
        try {
            update.cancel ();
        } catch (Error e) {
            error (e.message);
        }

        // A discrete-image system uses sysupdate
        put (path_in ("cmdline"), "mount.usr=dissect\n");
        var sysupdate = new Backends.SystemUpdate ();
        int64 time = -1;
        sysupdate.get_last_refresh_time.begin ((obj, res) => {
            try {
                time = sysupdate.get_last_refresh_time.end (res);
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => time == 0, "sysupdate's answer");
    }

    public void add_update_tests () {
        Test.add_func ("/updates/bootc/staged", test_bootc_staged);
        Test.add_func ("/updates/bootc/available", test_bootc_available);
        Test.add_func ("/updates/bootc/no-package-list", test_bootc_without_label);
        Test.add_func ("/updates/bootc/no-snapshots", test_bootc_without_snapshots);
        Test.add_func ("/updates/bootc/update", test_bootc_update);
        Test.add_func ("/updates/bootc/update-without-helper", test_bootc_update_without_helper);
        Test.add_func ("/updates/bootc/update-refused", test_bootc_update_refused);
        Test.add_func ("/updates/bootc/cancel", test_bootc_cancel);
        Test.add_func ("/updates/sysupdate", test_sysupdate);
        Test.add_func ("/updates/provider", test_system_update);
    }
}
