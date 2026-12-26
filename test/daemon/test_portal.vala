/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The settings portal is a program of its own: it is run as built and asked over the bus. */
namespace DaemonTests {
    private const string PORTAL_NAME = "org.freedesktop.impl.portal.desktop.oculus.settings-daemon";

    private Subprocess start (string[] argv, out string output, out string errors, out int status) {
        output = "";
        errors = "";
        status = -1;
        try {
            var process = new Subprocess.newv (argv, SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE);
            process.communicate_utf8 (null, null, out output, out errors);
            status = process.get_exit_status ();
            return process;
        } catch (Error e) {
            error (e.message);
        }
    }

    private void test_portal_options () {
        string output, errors;
        int status;
        start ({ programs[0], "--version" }, out output, out errors, out status);
        assert_cmpint (status, CompareOperator.EQ, 0);
        assert_true (output.has_prefix ("27."));
        start ({ programs[0], "--no-such-option" }, out output, out errors, out status);
        assert_cmpint (status, CompareOperator.EQ, 1);
        assert_true ("--help" in errors);
        start ({ "env", "DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent", programs[0] }, out output, out errors, out status);
        assert_cmpint (status, CompareOperator.EQ, 2);
        assert_true ("No session bus" in errors);
    }

    private void test_portal_settings () {
        var accounts = new FakeAccountsService ();
        accounts.pantheon.prefers_color_scheme = 1;
        accounts.user.accent_color = 6;
        var a11y = new GLib.Settings ("io.elementary.settings-daemon.a11y");
        var datetime = new GLib.Settings ("io.elementary.settings-daemon.datetime");
        a11y.set_string ("contrast", "more");
        a11y.set_string ("reduced-motion", "reduce");
        datetime.set_boolean ("show-weeks", true);
        GLib.Settings.sync ();

        Subprocess portal;
        try {
            portal = new Subprocess (SubprocessFlags.NONE, programs[0]);
        } catch (Error e) {
            error (e.message);
        }
        var client = new Client (PORTAL_NAME, "/org/freedesktop/portal/desktop", "org.freedesktop.impl.portal.Settings");
        wait_until (() => {
            try {
                client.call ("Read", new Variant ("(ss)", "org.freedesktop.appearance", "color-scheme"));
                return true;
            } catch (Error e) {
                return false;
            }
        }, "the portal");

        try {
            assert_cmpstr (read (client, "org.freedesktop.appearance", "color-scheme"), CompareOperator.EQ, "uint32 1");
            assert_cmpstr (read (client, "org.freedesktop.appearance", "contrast"), CompareOperator.EQ, "uint32 1");
            assert_cmpstr (read (client, "org.freedesktop.appearance", "reduced-motion"), CompareOperator.EQ, "uint32 1");
            assert_cmpstr (read (client, "io.elementary.settings-daemon.datetime", "show-weeks"), CompareOperator.EQ, "true");
            assert_true (read (client, "org.freedesktop.appearance", "accent-color").has_prefix ("(0.21176"));
            assert_cmpstr (read (client, "io.elementary.settings-daemon.interface", "theme"), CompareOperator.EQ, "'watson'");
            client.refused ("Read", new Variant ("(ss)", "org.freedesktop.appearance", "nothing"), "not found");
            client.refused ("Read", new Variant ("(ss)", "no.such.namespace", "key"), "not found");

            assert_cmpint (read_all (client, {}).length, CompareOperator.EQ, 4);
            assert_cmpint (read_all (client, { "" }).length, CompareOperator.EQ, 4);
            assert_cmpstr (read_all (client, { "org.freedesktop.*" })[0], CompareOperator.EQ, "org.freedesktop.appearance");
            assert_cmpint (read_all (client, { "io.elementary.settings-daemon.datetime" }).length, CompareOperator.EQ, 1);
            assert_cmpint (read_all (client, { "org.example" }).length, CompareOperator.EQ, 0);

            // Every accent color has its own shade
            var shades = new GenericSet<string> (str_hash, str_equal);
            var shade = read (client, "org.freedesktop.appearance", "accent-color");
            for (int color = 1; color <= 12; color++) {
                var previous = shade;
                accounts.user.accent_color = color;
                wait_until (() => {
                    try {
                        shade = read (client, "org.freedesktop.appearance", "accent-color");
                    } catch (Error e) {
                        error (e.message);
                    }
                    return shade != previous;
                }, "accent color %d".printf (color));
                shades.add (shade);
            }
            assert_cmpint64 ((int64) shades.length, CompareOperator.EQ, 12);
            assert_cmpstr (read (client, "org.freedesktop.appearance", "accent-color"), CompareOperator.EQ, "(0.0, 0.0, 0.0)");

            client.signals = {};
            accounts.pantheon.prefers_color_scheme = 2;
            wait_until (() => client.signals.length == 1, "the color scheme signal");
            assert_cmpstr (client.signals[0], CompareOperator.EQ, "SettingChanged ('org.freedesktop.appearance', 'color-scheme', <uint32 2>)");

            client.signals = {};
            a11y.set_string ("contrast", "less");
            GLib.Settings.sync ();
            wait_until (() => "SettingChanged ('org.freedesktop.appearance', 'contrast', <uint32 2>)" in client.signals, "contrast");
            a11y.set_string ("reduced-motion", "no-preference");
            GLib.Settings.sync ();
            wait_until (() => "SettingChanged ('org.freedesktop.appearance', 'reduced-motion', <uint32 0>)" in client.signals, "motion");
            datetime.set_boolean ("show-weeks", false);
            GLib.Settings.sync ();
            wait_until (() => "SettingChanged ('io.elementary.settings-daemon.datetime', 'show-weeks', <false>)" in client.signals, "weeks");
            var mine = new GLib.Settings ("io.elementary.settings-daemon.interface");
            mine.set_string ("theme", "stained-glass");
            GLib.Settings.sync ();
            wait_until (() => "SettingChanged ('io.elementary.settings-daemon.interface', 'theme', <'stained-glass'>)" in client.signals, "theme");
            assert_cmpstr (read (client, "io.elementary.settings-daemon.interface", "theme"), CompareOperator.EQ, "'stained-glass'");
            mine.reset ("theme");

            // Another instance takes over, and this one leaves
            client.connection.call_sync (
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                new Variant ("(su)", PORTAL_NAME, 2), null, DBusCallFlags.NONE, -1
            );
            bool exited = false;
            portal.wait_async.begin (null, (obj, res) => exited = true);
            wait_until (() => exited, "the portal to exit");
            assert_true (portal.get_successful ());
        } catch (Error e) {
            error (e.message);
        }
    }

    private string read (Client client, string space, string key) throws Error {
        return client.call ("Read", new Variant ("(ss)", space, key)).get_child_value (0).get_variant ().print (true);
    }

    private string[] read_all (Client client, string[] patterns) throws Error {
        var reply = client.call ("ReadAll", new Variant ("(^as)", patterns)).get_child_value (0);
        string[] names = {};
        for (size_t i = 0; i < reply.n_children (); i++) {
            names += reply.get_child_value (i).get_child_value (0).get_string ();
        }
        return names;
    }

    public void add_portal_tests (TestSuite suite) {
        add_case (suite, "options", test_portal_options);
        add_case (suite, "settings", test_portal_settings);
    }
}
