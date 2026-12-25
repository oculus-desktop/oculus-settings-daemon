/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon;

namespace DaemonTests {
    private Granite.MessageDialog? open_dialog () {
        foreach (unowned var window in Gtk.Window.list_toplevels ()) {
            if (window is Granite.MessageDialog && window.visible) {
                return (Granite.MessageDialog) window;
            }
        }
        return null;
    }

    private Gtk.Widget? find_widget (Gtk.Widget widget, Type type, string label) {
        if (widget.get_type ().is_a (type)) {
            var button = widget as Gtk.Button;
            var check = widget as Gtk.CheckButton;
            if ((button != null && button.label == label) || (check != null && check.label == label)) {
                return widget;
            }
        }
        for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
            var found = find_widget (child, type, label);
            if (found != null) {
                return found;
            }
        }
        return null;
    }

    private class Offer : Object {
        public string? answer = null;

        public Offer (Backends.GameProtection protection) {
            protection.offer.begin ((obj, res) => answer = protection.offer.end (res));
        }
    }

    private void press (string label) {
        var button = (Gtk.Button) find_widget (open_dialog (), typeof (Gtk.Button), label);
        button.clicked ();
    }

    private void test_game_protection () {
        var login = fake_login ();
        var opened = fake_settings_handler ();
        var settings = new GLib.Settings ("io.elementary.settings-daemon.gaming");
        var state = path_in ("protection-state");
        var calls = path_in ("protection-calls");
        fake_program ("pkexec", ("echo \"$2\" >> '%s'\n"
            + "[ -e '%s' ] || { echo 'no helper' >&2; exit 127; }\n"
            + "case $2 in status) printf '{\"state\":\"%%s\"}' \"$(cat '%s')\";; on) [ ! -e '%s' ];; esac")
            .printf (calls, state, state, path_in ("refuse")));

        var protection = new Backends.GameProtection ();
        Backends.GameProtection.assume_administrator = true;

        // An image without the helper offers nothing
        var offer = new Offer (protection);
        wait_until (() => offer.answer != null, "no helper");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "later");

        put (state, "on");
        offer = new Offer (protection);
        wait_until (() => offer.answer != null, "already on");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "on");

        // Without administrator rights the Settings page is shown instead
        put (state, "off");
        Backends.GameProtection.assume_administrator = false;
        offer = new Offer (protection);
        wait_until (() => offer.answer != null, "the page");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "later");
        wait_until (() => "settings://security/game-protection" in slurp (opened), "Settings");
        Backends.GameProtection.assume_administrator = true;

        offer = new Offer (protection);
        wait_until (() => open_dialog () != null, "the dialog");
        assert_cmpstr (open_dialog ().primary_text, CompareOperator.EQ, "Turn on game protection to play Fortnite?");
        // A second launcher does not get a second dialog
        var second = new Offer (protection);
        wait_until (() => second.answer != null, "the second launcher");
        assert_cmpstr (second.answer, CompareOperator.EQ, "later");
        press ("Not Now");
        wait_until (() => offer.answer != null, "not now");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "later");
        assert_false (settings.get_boolean ("game-protection-never"));

        // A closed password prompt leaves everything as it was
        put (path_in ("refuse"), "");
        offer = new Offer (protection);
        wait_until (() => open_dialog () != null, "the dialog");
        press ("Turn On and Restart");
        wait_until (() => offer.answer != null, "the refusal");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "later");
        assert_cmpint (login.reboots, CompareOperator.EQ, 0);

        FileUtils.remove (path_in ("refuse"));
        offer = new Offer (protection);
        wait_until (() => open_dialog () != null, "the dialog");
        press ("Turn On and Restart");
        wait_until (() => offer.answer != null && login.reboots == 1, "the restart");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "started");
        assert_true (slurp (calls).has_suffix ("status\non\n"));

        // Set up already: only the restart is offered
        put (state, "pending-on");
        offer = new Offer (protection);
        wait_until (() => open_dialog () != null, "the restart dialog");
        assert_cmpstr (open_dialog ().primary_text, CompareOperator.EQ, "Restart to turn on game protection?");
        press ("Restart Now");
        wait_until (() => offer.answer != null && login.reboots == 2, "the restart");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "started");
        assert_true (slurp (calls).has_suffix ("on\nstatus\n"));

        put (state, "off");
        offer = new Offer (protection);
        wait_until (() => open_dialog () != null, "the dialog");
        ((Gtk.CheckButton) find_widget (open_dialog (), typeof (Gtk.CheckButton), "Don't ask again")).active = true;
        press ("Not Now");
        wait_until (() => offer.answer != null, "never");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "never");
        assert_true (settings.get_boolean ("game-protection-never"));
        offer = new Offer (protection);
        wait_until (() => offer.answer != null, "never again");
        assert_cmpstr (offer.answer, CompareOperator.EQ, "never");
        assert_null (open_dialog ());

        settings.reset ("game-protection-never");
        Backends.GameProtection.assume_administrator = null;
        bus.release ("org.freedesktop.login1");
    }

    public class FakeShell : Object, ShellKeyGrabber {
        public string[] grabbed = {};
        public int ungrabs = 0;
        /** The number given to the first shortcut of the last grab */
        public uint first = 0;
        private uint next = 100;

        public uint grab_accelerator (string accelerator, ActionMode mode_flags, Meta.KeyBindingFlags grab_flags)
        throws DBusError, IOError {
            return 0;
        }

        public uint[] grab_accelerators (Accelerator[] accelerators) throws DBusError, IOError {
            uint[] ids = {};
            string[] names = {};
            first = next;
            foreach (var accelerator in accelerators) {
                names += accelerator.name;
                ids += next++;
            }
            grabbed = names;
            return ids;
        }

        public bool ungrab_accelerator (uint action) throws DBusError, IOError {
            return true;
        }

        public bool ungrab_accelerators (uint[] actions) throws DBusError, IOError {
            ungrabs++;
            return true;
        }

        public void show_osd (HashTable<string, Variant> parameters) throws DBusError, IOError {
        }

        public void press (uint id) {
            var parameters = new HashTable<string, Variant> (str_hash, str_equal);
            parameters["timestamp"] = new Variant.uint32 (1);
            accelerator_activated (id, parameters);
        }
    }

    public class FakeGala : Object, DesktopIntegration {
        public string[] running = {};
        public string[] windows = {};
        public bool broken = false;
        public uint64 focused = 0;

        public DesktopIntegration.RunningApplication[] get_running_applications () throws DBusError, IOError {
            DesktopIntegration.RunningApplication[] apps = {};
            foreach (unowned var id in running) {
                apps += DesktopIntegration.RunningApplication () {
                    app_id = id, details = new HashTable<unowned string, Variant> (str_hash, str_equal)
                };
            }
            return apps;
        }

        public DesktopIntegration.Window[] get_windows () throws DBusError, IOError {
            if (broken) {
                throw new IOError.FAILED ("no windows");
            }
            DesktopIntegration.Window[] list = {};
            uint64 uid = 7;
            foreach (unowned var id in windows) {
                var properties = new HashTable<unowned string, Variant> (str_hash, str_equal);
                properties["app-id"] = new Variant.string (id);
                list += DesktopIntegration.Window () { uid = uid++, properties = properties };
            }
            return list;
        }

        public void focus_window (uint64 uid) throws DBusError, IOError {
            focused = uid;
        }
    }

    private void test_shortcuts () {
        var shell = new FakeShell ();
        var gala = new FakeGala ();
        bus.run (() => {
            bus.connection.register_object<ShellKeyGrabber> ("/org/gnome/Shell", shell);
            bus.connection.register_object<DesktopIntegration> ("/com/oculusdesktop/gala/DesktopIntegration", gala);
        });
        bus.own ("org.gnome.Shell");
        bus.own ("com.oculusdesktop.gala.DesktopIntegration");

        var record = path_in ("launched");
        var script = fake_program ("app", "echo \"$@\" >> '%s'".printf (record));
        put (path_in ("data/applications/test-app.desktop"),
             ("[Desktop Entry]\nType=Application\nName=Test\nExec=%s plain\nActions=new;\n"
              + "[Desktop Action new]\nName=New\nExec=%s action\n").printf (script, script));

        // A shortcut left over from GNOME is carried over
        var gsd = new GLib.Settings ("org.gnome.settings-daemon.plugins.media-keys");
        const string OLD = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/";
        var custom = new GLib.Settings.with_path ("org.gnome.settings-daemon.plugins.media-keys.custom-keybinding", OLD);
        custom.set_string ("command", script + " carried");
        custom.set_string ("binding", "<Super>o");
        gsd.set_strv ("custom-keybindings", { OLD });

        var settings = new GLib.Settings ("io.elementary.settings-daemon.applications");
        var command = script + " command";
        settings.set_value ("application-shortcuts", new Variant.parsed (
            "[(0, 'test-app.desktop', @a{sv} {}, ['<Super>a', '<Super>x']), (1, 'false', @a{sv} {}, @as []), (0, 'test-app.desktop', {'action': <'new'>}, ['<Super>b']),"
            + " (1, %s, @a{sv} {}, ['<Super>c'])]", command
        ));

        var backend = new Backends.ApplicationShortcuts ();
        wait_until (() => shell.grabbed.length == 5 && gsd.get_strv ("custom-keybindings").length == 0, "the grabs");
        run_for (300);
        assert_cmpint (shell.grabbed.length, CompareOperator.EQ, 5);
        assert_true ("<Super>o" in shell.grabbed);

        // A change to the list grabs it anew
        var saved = settings.get_value ("application-shortcuts");
        settings.set_value ("application-shortcuts", new Variant.parsed ("[(1, 'true', @a{sv} {}, ['<Super>z'])]"));
        wait_until (() => shell.ungrabs == 1 && shell.grabbed.length == 1, "the new grab");
        settings.set_value ("application-shortcuts", saved);
        wait_until (() => shell.ungrabs == 2 && shell.grabbed.length == 5, "the old grabs again");
        run_for (200);
        var first = shell.first;

        // Both keys of the first shortcut, and every later one still on its own action
        press_and_expect (shell, first, record, "plain");
        press_and_expect (shell, first + 1, record, "plain");
        press_and_expect (shell, first + 2, record, "action");
        press_and_expect (shell, first + 3, record, "command");
        press_and_expect (shell, first + 4, record, "carried");

        // A running app with a window is brought forward instead of started again
        gala.running = { "test-app.desktop" };
        gala.windows = { "other.desktop", "test-app.desktop" };
        FileUtils.remove (record);
        bus.run (() => shell.press (first));
        wait_until (() => gala.focused == 8, "the window");
        run_for (200);
        assert_cmpstr (slurp (record), CompareOperator.EQ, "");

        // Running without a window, or with windows that cannot be listed: started
        gala.windows = {};
        press_and_expect (shell, first, record, "plain");
        gala.broken = true;
        press_and_expect (shell, first, record, "plain");

        // An unknown number does nothing
        FileUtils.remove (record);
        bus.run (() => shell.press (9999));
        run_for (300);
        assert_cmpstr (slurp (record), CompareOperator.EQ, "");

        backend = null;
        settings.reset ("application-shortcuts");
        bus.release ("org.gnome.Shell");
        bus.release ("com.oculusdesktop.gala.DesktopIntegration");
    }

    private void press_and_expect (FakeShell shell, uint id, string record, string expected) {
        FileUtils.remove (record);
        bus.run (() => shell.press (id));
        wait_until (() => slurp (record) == expected + "\n", expected);
    }

    [DBus (name = "org.freedesktop.fwupd")]
    public class FakeFwupd : Object {
        [DBus (visible = false)]
        public string upgrade_version = "2.0";

        private HashTable<string, Variant> device (string id, uint64 flags) {
            var entry = new HashTable<string, Variant> (str_hash, str_equal);
            entry["DeviceId"] = new Variant.string (id);
            entry["Name"] = new Variant.string ("Dock");
            entry["Version"] = new Variant.string ("1.0");
            entry["Flags"] = new Variant.uint64 (flags);
            return entry;
        }

        // Fwupd.DeviceFlags.UPDATABLE is bit 1
        public HashTable<string, Variant>[] get_devices () throws DBusError, IOError {
            return { device ("1111111111111111111111111111111111111111", 2),
                     device ("2222222222222222222222222222222222222222", 0),
                     device ("3333333333333333333333333333333333333333", 2) };
        }

        public HashTable<string, Variant>[] get_upgrades (string id) throws DBusError, IOError {
            if (id.has_prefix ("3")) {
                throw new IOError.FAILED ("nothing for this one");
            }
            var release = new HashTable<string, Variant> (str_hash, str_equal);
            release["Version"] = new Variant.string (upgrade_version);
            return { release };
        }
    }

    private void test_application () {
        var notifications = fake_notifications ();
        var accounts = new FakeAccountsService ();
        var opened = fake_settings_handler ();
        var fwupd = new FakeFwupd ();
        bus.run (() => bus.connection.register_object ("/", fwupd));
        bus.own ("org.freedesktop.fwupd");
        Utils.proc_cmdline_path = path_in ("cmdline");
        Utils.ostree_booted_path = path_in ("ostree-booted");
        put (path_in ("cmdline"), "quiet\n");
        Backends.GpuMode.STATUS_PATH = path_in ("gpu-mode.json");
        Backends.NvidiaSecureBoot.STATUS_PATH = path_in ("mok-status.json");
        Backends.InterfaceSettings.OCULUS_GREETER_WALLPAPER_DIR = path_in ("greeter");
        Utils.GpuLaunch.gpu_mode_path = path_in ("gpu-mode.json");
        accounts.pantheon.prefers_accent_color = 2;

        var app = new SettingsDaemon.Application ();
        try {
            app.register (null);
        } catch (Error e) {
            error (e.message);
        }

        // AccountsService gets the session's settings
        wait_until (() => accounts.user.accent_color == 2, "the accent color");
        assert_cmpint64 ((int64) accounts.user.night_light_temperature, CompareOperator.EQ, 2700);

        // The bridges and the update service are on the bus
        var client = new Client (app.get_dbus_connection ().unique_name, app.get_dbus_object_path (),
                                 "io.elementary.settings_daemon.SystemUpdate");
        client.refused ("GetCurrentState", null, "No system update provider");
        var bus_client = new Client ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus");
        string[] names = { "com.oculusdesktop.AppBridge", "com.oculusdesktop.TunnelBridge" };
        foreach (unowned var name in names) {
            wait_until (() => {
                try {
                    return bus_client.call ("NameHasOwner", new Variant ("(s)", name)).get_child_value (0).get_boolean ();
                } catch (Error e) {
                    error (e.message);
                }
            }, name);
        }

        app.activate_action ("check-firmware-updates", null);
        wait_until (() => notifications.find ("Firmware Update Available") != null, "the firmware notice");
        // Startup checks too: let both notices arrive, so the one held here is the one that gets withdrawn
        run_for (500);
        var shown = notifications.find ("Firmware Update Available");
        assert_cmpstr (shown.body, CompareOperator.EQ, "1 update is available for your hardware");

        fwupd.upgrade_version = "1.0";
        app.activate_action ("check-firmware-updates", null);
        wait_until (() => shown.closed, "the notice to be withdrawn");

        string[,] actions = {
            { "show-hardware", "settings://about/hardware" },
            { "show-gamepad", "settings://input/gamepad" },
            { "show-firmware-updates", "settings://about/firmware" },
            { "show-updates", "settings://about/os" }
        };
        for (int i = 0; i < actions.length[0]; i++) {
            app.activate_action (actions[i, 0], null);
            var uri = actions[i, 1];
            wait_until (() => uri in slurp (opened), uri);
        }

        accounts.stop ();
        bus.release ("org.freedesktop.fwupd");
    }

    private void test_program () {
        try {
            var process = new Subprocess (SubprocessFlags.STDOUT_PIPE, programs[1], "--version");
            string output;
            process.communicate_utf8 (null, null, out output, null);
            assert_true (process.get_successful ());
            assert_true (output.has_prefix ("27."));
        } catch (Error e) {
            error (e.message);
        }
    }

    public void add_ui_tests () {
        Test.add_func ("/ui/program", test_program);
        Test.add_func ("/ui/game-protection", test_game_protection);
        Test.add_func ("/ui/shortcuts", test_shortcuts);
        Test.add_func ("/ui/application", test_application);
    }
}
