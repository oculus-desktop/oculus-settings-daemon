/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon;

namespace DaemonTests {
    [DBus (name = "net.hadess.PowerProfiles")]
    public class FakePowerProfiles : Object {
        private HashTable<string, Variant>[] _profiles = {};
        public HashTable<string, Variant>[] profiles { owned get { return _profiles; } }
        public string active_profile { owned get; set; default = "balanced"; }

        [DBus (visible = false)]
        public void add (string name) {
            var profile = new HashTable<string, Variant> (str_hash, str_equal);
            profile["Profile"] = new Variant.string (name);
            _profiles += profile;
        }
    }

    private void test_power_profiles () {
        var settings = new GLib.Settings ("io.elementary.settings-daemon.power");
        settings.set_string ("profile-plugged-in", "performance");
        settings.set_string ("profile-on-good-battery", "power-saver");
        var upower = fake_upower ();
        var profiles = new FakePowerProfiles ();
        profiles.add ("power-saver");
        profiles.add ("balanced");
        profiles.add ("performance");
        bus.run (() => bus.connection.register_object ("/net/hadess/PowerProfiles", profiles));
        bus.own ("net.hadess.PowerProfiles");

        var backend = new Backends.PowerProfilesSync ();
        wait_until (() => profiles.active_profile == "performance", "the plugged in profile");
        // The proxy has to be listening before the change is announced
        run_for (200);
        upower.set_battery (true);
        wait_until (() => profiles.active_profile == "power-saver", "the battery profile");
        settings.set_string ("profile-on-good-battery", "balanced");
        wait_until (() => profiles.active_profile == "balanced", "the new choice");

        // A profile this computer does not have is not set
        settings.set_string ("profile-on-good-battery", "turbo");
        run_for (200);
        assert_cmpstr (profiles.active_profile, CompareOperator.EQ, "balanced");

        // Without either service, nothing is set
        bus.release ("net.hadess.PowerProfiles");
        bus.release ("org.freedesktop.UPower");
        run_for (200);
        settings.set_string ("profile-on-good-battery", "performance");
        run_for (200);
        assert_cmpstr (profiles.active_profile, CompareOperator.EQ, "balanced");
        backend = null;
    }

    private FakeDevice add_fake_device (string path, uint32 type, string model, uint32 level, uint32 warning) {
        var device = new FakeDevice () { device_type = type, model = model, battery_level = level, warning_level = warning };
        bus.run (() => bus.connection.register_object (path, device));
        return device;
    }

    private void test_gamepad_notifier () {
        var notifications = fake_notifications ();
        var app = TestApplication.create ();
        var upower = fake_upower ();
        var OLD = "/org/freedesktop/UPower/devices/gaming_input_old";
        var MOUSE = "/org/freedesktop/UPower/devices/mouse";
        var NEW = "/org/freedesktop/UPower/devices/gaming_input_new";
        add_fake_device (OLD, 12, "Old Pad", 3, 1);
        add_fake_device (MOUSE, 5, "Mouse", 4, 4);
        upower.devices = { OLD, MOUSE };

        var backend = new Backends.GamepadNotifier (app);
        // A controller that was already there is not announced, but its low battery is
        wait_until (() => notifications.find ("Controller battery is low") != null, "the low battery");
        assert_cmpstr (notifications.find ("Controller battery is low").body, CompareOperator.EQ, "Old Pad needs charging soon.");
        run_for (200);
        assert_null (notifications.find ("Controller connected"));
        assert_cmpint64 ((int64) notifications.count (), CompareOperator.EQ, 1);

        var pad = add_fake_device (NEW, 12, "New Pad", 8, 1);
        bus.run (() => upower.device_added (new ObjectPath (NEW)));
        wait_until (() => notifications.find ("Controller connected") != null, "the new controller");
        assert_cmpstr (notifications.find ("Controller connected").body, CompareOperator.EQ, "New Pad");
        var connected = notifications.find ("Controller connected");

        pad.warning_level = 4;
        bus.changed (NEW, FakeDevice.IFACE, "WarningLevel", new Variant.uint32 (4));
        wait_until (() => notifications.count () == 3, "the second warning");
        var warning = notifications.find ("Controller battery is low");
        assert_cmpstr (warning.body, CompareOperator.EQ, "New Pad needs charging soon.");

        // Charging takes the warning back
        pad.warning_level = 1;
        bus.changed (NEW, FakeDevice.IFACE, "WarningLevel", new Variant.uint32 (1));
        wait_until (() => warning.closed, "the warning to be withdrawn");

        bus.run (() => upower.device_removed (new ObjectPath (NEW)));
        wait_until (() => connected.closed, "the announcement to be withdrawn");

        backend = null;
        bus.release ("org.freedesktop.UPower");
    }

    private void test_gamepad_activity () {
        var session = fake_session_manager ();
        Backends.GamepadActivity.SETTLE_SECONDS = 1;
        var backend = new Backends.GamepadActivity ();

        backend.activity ();
        wait_until (() => session.log.length == 1, "the inhibitor");
        assert_cmpstr (session.log[0], CompareOperator.EQ, "inhibit com.oculusdesktop.settings-daemon 8");
        // More input keeps the one inhibitor
        backend.activity ();
        run_for (200);
        assert_cmpint (session.log.length, CompareOperator.EQ, 1);
        wait_until (() => session.log.length == 2, "the release");
        assert_cmpstr (session.log[1], CompareOperator.EQ, "uninhibit 42");

        backend.activity ();
        wait_until (() => session.log.length == 3, "a new inhibitor");
        backend = null;
        bus.release ("org.gnome.SessionManager");
    }

    private void test_gpu_mode () {
        var notifications = fake_notifications ();
        var app = TestApplication.create ();
        var status = path_in ("gpu-mode.json");
        Backends.GpuMode.STATUS_PATH = status;

        var backend = new Backends.GpuMode (app);
        run_for (100);
        assert_cmpint64 ((int64) notifications.count (), CompareOperator.EQ, 0);

        put (status, "{\"restart_needed\": true, \"mode\": \"intel\"}");
        wait_until (() => notifications.count () == 1, "the reminder");
        var first = notifications.find ("Restart to change graphics");
        assert_true (first.body.has_prefix ("Restart to switch to Intel graphics only."));

        // The same choice is said once
        put (status, "{\"restart_needed\": true, \"mode\": \"intel\", \"x\": 1}");
        run_for (1200);
        assert_cmpint64 ((int64) notifications.count (), CompareOperator.EQ, 1);

        put (status, "{\"restart_needed\": true, \"mode\": \"nvidia\"}");
        wait_until (() => notifications.count () == 2, "the NVIDIA reminder");
        assert_cmpstr (notifications.find ("Restart to change graphics").body, CompareOperator.EQ, "Restart to switch to NVIDIA graphics only.");
        put (status, "{\"restart_needed\": true}");
        wait_until (() => notifications.count () == 3, "the hybrid reminder");
        var last = notifications.find ("Restart to change graphics");
        assert_true (last.body.has_prefix ("Restart to switch to Hybrid graphics."));

        put (status, "{\"restart_needed\": false}");
        wait_until (() => last.closed, "the reminder to be withdrawn");
        backend = null;
    }

    private void test_secure_boot () {
        var notifications = fake_notifications ();
        var app = TestApplication.create ();
        var status = path_in ("mok-status.json");
        Backends.NvidiaSecureBoot.STATUS_PATH = status;
        put (status, "{\"status\": \"needs-enrollment\"}");

        var backend = new Backends.NvidiaSecureBoot (app);
        wait_until (() => notifications.count () == 1, "the approval request");
        var shown = notifications.find ("NVIDIA graphics need approval");
        assert_nonnull (shown);

        put (status, "{\"status\": \"needs-enrollment\", \"again\": true}");
        run_for (1200);
        assert_cmpint64 ((int64) notifications.count (), CompareOperator.EQ, 1);

        put (status, "{\"status\": \"enrolled\"}");
        wait_until (() => shown.closed, "the request to be withdrawn");
        backend = null;
    }

    private void test_gpu_choice_files () {
        var upower = fake_upower ();
        fake_switcheroo ();
        Utils.GpuLaunch.gpu_mode_path = path_in ("gpu-mode-choice.json");
        var settings = new GLib.Settings ("io.elementary.settings-daemon.graphics");
        settings.set_value ("app-gpu", new Variant.parsed ("{'net.lutris.Lutris': ('discrete', 'integrated')}"));
        DirUtils.create_with_parents (path_in ("system-flatpak/app/net.lutris.Lutris"), 0755);
        DirUtils.create_with_parents (path_in ("data/flatpak/app/com.valvesoftware.Steam"), 0755);
        var lutris = path_in ("home/.var/app/net.lutris.Lutris/config/oculus-gpu.env");
        var steam = path_in ("home/.var/app/com.valvesoftware.Steam/config/oculus-gpu.env");
        var absent = path_in ("home/.var/app/org.quadrahq.Quadra/config/oculus-gpu.env");
        put (absent, "left over\n");

        var backend = new Backends.GpuChoiceFiles ();
        wait_until (() => FileUtils.test (lutris, FileTest.EXISTS) && FileUtils.test (steam, FileTest.EXISTS), "the files");
        assert_cmpstr (slurp (lutris), CompareOperator.EQ, "DRI_PRIME=1\n__NV_PRIME_RENDER_OFFLOAD=1\n");
        assert_cmpstr (slurp (steam), CompareOperator.EQ, "DRI_PRIME=1\n__NV_PRIME_RENDER_OFFLOAD=1\n");
        assert_false (FileUtils.test (absent, FileTest.EXISTS));

        // On battery the other choice applies; the variables of the unused GPU are cleared
        run_for (100);
        upower.set_battery (true);
        wait_until (() => slurp (lutris) == "DRI_PRIME=0\n__NV_PRIME_RENDER_OFFLOAD\n", "the battery choice");
        assert_cmpstr (slurp (steam), CompareOperator.EQ, "DRI_PRIME=1\n__NV_PRIME_RENDER_OFFLOAD=1\n");

        // What a launcher started by the daemon gets
        var launcher = new SubprocessLauncher (SubprocessFlags.STDOUT_PIPE);
        Utils.GpuLaunch.apply (launcher, "com.valvesoftware.Steam");
        try {
            var process = launcher.spawnv ({ "sh", "-c", "echo $DRI_PRIME $OCULUS_GPU_APP" });
            string output;
            process.communicate_utf8 (null, null, out output, null);
            assert_cmpstr (output, CompareOperator.EQ, "1 com.valvesoftware.Steam\n");
        } catch (Error e) {
            error (e.message);
        }

        // With one GPU to draw with there is nothing to choose
        put (path_in ("gpu-mode-choice.json"), "{\"gpu_choice\":false}");
        assert_null (Utils.GpuLaunch.gpus ());
        settings.set_value ("app-gpu", new Variant.parsed ("@a{s(ss)} {}"));
        wait_until (() => !FileUtils.test (lutris, FileTest.EXISTS) && !FileUtils.test (steam, FileTest.EXISTS), "removal");

        backend = null;
        bus.release ("net.hadess.SwitcherooControl");
        bus.release ("org.freedesktop.UPower");
    }

    public void add_hardware_tests () {
        Test.add_func ("/hardware/power-profiles", test_power_profiles);
        Test.add_func ("/hardware/gamepad-notifier", test_gamepad_notifier);
        Test.add_func ("/hardware/gamepad-activity", test_gamepad_activity);
        Test.add_func ("/hardware/gpu-mode", test_gpu_mode);
        Test.add_func ("/hardware/secure-boot", test_secure_boot);
        Test.add_func ("/hardware/gpu-choice-files", test_gpu_choice_files);
    }
}
