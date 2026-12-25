/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon;

namespace DaemonTests {
    private const string CALLER = "net.lutris.Lutris";

    /** The bus names this test process as the sandboxed app. */
    private void sandboxed_as (string? app_id) {
        Utils.CallerInfo.proc_root_path = path_in ("proc");
        var info = Path.build_filename (path_in ("proc"), ((int) Posix.getpid ()).to_string (), "root", ".flatpak-info");
        if (app_id == null) {
            FileUtils.remove (info);
        } else {
            put (info, "[Application]\nname=%s\n".printf (app_id));
        }
    }

    private class Client : Object {
        public DBusConnection connection;
        public string name;
        public string path;
        public string iface;
        internal string[] signals = {};

        public Client (string name, string path, string iface) {
            this.name = name;
            this.path = path;
            this.iface = iface;
            try {
                connection = new DBusConnection.for_address_sync (
                    Environment.get_variable ("DBUS_SESSION_BUS_ADDRESS"),
                    DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
                );
            } catch (Error e) {
                error (e.message);
            }
            connection.signal_subscribe (null, iface, null, path, null, DBusSignalFlags.NONE, (c, sender, p, i, member, parameters) => {
                signals += member + " " + parameters.print (false);
            });
        }

        public Variant call (string method, Variant? parameters) throws Error {
            Variant? reply = null;
            Error? failure = null;
            bool done = false;
            connection.call.begin (name, path, iface, method, parameters, null, DBusCallFlags.NONE, 20000, null, (obj, res) => {
                try {
                    reply = connection.call.end (res);
                } catch (Error e) {
                    failure = e;
                }
                done = true;
            });
            wait_until (() => done, method, 30);
            if (failure != null) {
                DBusError.strip_remote_error (failure);
                throw failure;
            }
            return reply;
        }

        public void refused (string method, Variant? parameters, string because) {
            try {
                var reply = call (method, parameters);
                error ("%s was answered: %s", method, reply.print (false));
            } catch (Error e) {
                if (!(because in e.message)) {
                    error ("%s: %s", method, e.message);
                }
            }
        }
    }

    private Variant run_request (string app_id, string selection, string[] args) {
        return new Variant ("(s@a{sv}^as)", app_id, new Variant.parsed (selection), args);
    }

    private void install_game (string id, string name, string categories) {
        DirUtils.create_with_parents (path_in ("system-flatpak/app/%s/x86_64/stable".printf (id)), 0755);
        FileUtils.symlink ("x86_64/stable", path_in ("system-flatpak/app/%s/current".printf (id)));
        put (path_in ("system-flatpak/exports/share/applications/%s.desktop".printf (id)),
             "[Desktop Entry]\nName=%s\nCategories=%s\n".printf (name, categories));
    }

    private void test_app_bridge () {
        install_game ("org.example.Game", "A Game", "Game;");
        install_game ("org.example.Editor", "An Editor", "Utility;");
        put (path_in ("app-bridge.conf"), "[Callers]\nApps=%s;\n[Launchers]\nApps=com.valvesoftware.Steam;\n".printf (CALLER));
        put (path_in ("game-launchers.conf"), "%s\n".printf (CALLER));
        Backends.GameDriveMigration.LAUNCHERS_PATH = path_in ("game-launchers.conf");
        Utils.GpuLaunch.gpu_mode_path = path_in ("no-gpu-mode.json");
        var opened = fake_settings_handler ();
        var release = path_in ("release");
        var started = path_in ("started");
        fake_program ("flatpak", "echo \"$@\" >> '%s'\nwhile [ ! -e '%s' ]; do sleep 0.05; done\nexit 7".printf (started, release));

        DBusConnection connection;
        Backends.AppBridge bridge;
        try {
            connection = Bus.get_sync (BusType.SESSION);
            bridge = new Backends.AppBridge (connection, path_in ("app-bridge.conf"));
            bridge.register ();
        } catch (Error e) {
            error (e.message);
        }
        var client = new Client (Backends.AppBridge.BUS_NAME, Backends.AppBridge.OBJECT_PATH, Backends.AppBridge.BUS_NAME);
        run_for (100);

        // Host programs and apps that are not listed are turned away
        sandboxed_as (null);
        client.refused ("ListApps", null, "Only Flatpak apps");
        sandboxed_as ("org.example.Other");
        client.refused ("ListApps", null, "not allowed");
        sandboxed_as (CALLER);

        try {
            var apps = client.call ("ListApps", null).get_child_value (0);
            assert_cmpint64 ((int64) apps.n_children (), CompareOperator.EQ, 1);
            assert_true (apps.print (false).contains ("org.example.Game"));
            assert_true (apps.print (false).contains ("A Game"));

            client.refused ("Run", run_request ("--help", "@a{sv} {}", {}), "Invalid app ID");
            client.refused ("Run", run_request ("org.example.Game", "{'command': <'sh'>}", {}), "Not allowed: command");
            client.refused ("Run", run_request ("org.example.Game", "{'arch': <1>}", {}), "must be a string");
            client.refused ("Run", run_request ("org.example.Game", "{'installation': <'/etc'>}", {}), "");
            client.refused ("Run", run_request ("org.example.Editor", "@a{sv} {}", {}), "cannot be started");

            var handle = client.call ("Run", run_request (
                "org.example.Game", "{'arch': <'x86_64'>, 'branch': <'stable'>, 'installation': <'system'>}", { "level1" }
            )).get_child_value (0).get_uint32 ();
            assert_cmpint64 ((int64) handle, CompareOperator.EQ, 1);
            wait_until (() => "level1" in slurp (started), "the game to start");
            assert_cmpstr (slurp (started), CompareOperator.EQ, "run --system --arch=x86_64 --branch=stable org.example.Game level1\n");

            // Only so many at once
            var limit = Utils.AppBridgePolicy.MAX_RUNNING_PER_APP;
            for (int i = 1; i < limit; i++) {
                client.call ("Run", run_request ("org.example.Game", "@a{sv} {}", {}));
            }
            client.refused ("Run", run_request ("org.example.Game", "@a{sv} {}", {}), "Too many");

            put (release, "");
            wait_until (() => client.signals.length == limit, "the exits");
            assert_true ("Exited (1, 7)" in client.signals);
            client.call ("Run", run_request ("org.example.Game", "@a{sv} {}", {}));
            wait_until (() => client.signals.length == limit + 1, "the last exit");

            // The Steam account: the last one used, or none
            client.refused ("SteamAccount", null, "no Steam account");
            var root = path_in ("home/.var/app/com.valvesoftware.Steam/.local/share/Steam");
            DirUtils.create_with_parents (Path.build_filename (root, "steamapps"), 0755);
            put (Path.build_filename (root, "config", "loginusers.vdf"),
                 "\"users\" { \"76561198000000000\" { \"PersonaName\" \"Sam\" \"MostRecent\" \"1\" } }");
            var account = client.call ("SteamAccount", null);
            assert_cmpstr (account.print (false), CompareOperator.EQ, "(('76561198000000000', 'Sam'),)");

            client.refused ("Install", new Variant ("(s)", "../x"), "Invalid app ID");
            client.call ("Install", new Variant ("(s)", "org.example.New"));
            wait_until (() => "appstream://org.example.New" in slurp (opened), "Software to open");

            // Game protection is only asked by launchers, through the dialog the daemon provides
            client.refused ("GameProtection", null, "may not ask");

            client.refused ("RunLaunchAction", new Variant ("(s)", "Bad Action"), "may not run");
        } catch (Error e) {
            error (e.message);
        }

        var services = new FakeAppServices ();
        bus.run (() => bus.connection.register_object ("/com/oculusdesktop/AppServices", services));
        bus.own ("com.oculusdesktop.AppServices");
        try {
            assert_cmpstr (client.call ("RunLaunchAction", new Variant ("(s)", "join")).print (false), CompareOperator.EQ, "(0,)");
            services.status = 3;
            assert_cmpstr (client.call ("RunLaunchAction", new Variant ("(s)", "join")).print (false), CompareOperator.EQ, "(3,)");
            assert_true (services.calls[0] == CALLER + " join");
        } catch (Error e) {
            error (e.message);
        }
        sandboxed_as ("org.example.Other");
        client.refused ("RunLaunchAction", new Variant ("(s)", "join"), "may not run");

        bridge.unregister ();
        sandboxed_as (CALLER);
        client.refused ("ListApps", null, "");
        bus.release ("com.oculusdesktop.AppServices");
    }

    [DBus (name = "com.oculusdesktop.AppServices")]
    public class FakeAppServices : Object {
        [DBus (visible = false)]
        internal string[] calls = {};
        [DBus (visible = false)]
        public int status = 0;

        public void run_launch_action (string app_id, string action, out int code, out string output) throws DBusError, IOError {
            calls += app_id + " " + action;
            code = status;
            output = "said\n";
        }
    }

    private Variant tunnel_request (string profile, uint port) {
        return new Variant ("(ssssu)", profile, "eu-west-1", "i-0123456789abcdef0", "db.internal", port);
    }

    private void test_tunnel_bridge () {
        const string APP = "io.github.ellie_commons.sequeler";
        put (path_in ("tunnel-bridge.conf"), "[Callers]\nApps=%s;\n".printf (APP));
        put (path_in ("aws/config"), "[profile work]\n[profile broken]\n[profile mute]\n");
        Environment.set_variable ("AWS_CONFIG_FILE", path_in ("aws/config"), true);
        Environment.set_variable ("AWS_SHARED_CREDENTIALS_FILE", path_in ("aws/none"), true);
        var log = path_in ("aws.log");
        var aws = fake_program ("fake-aws", ("echo \"$@\" >> '%s'\n"
            + "case \"$*\" in\n"
            + "*'--profile broken'*) echo 'The SSO session has expired'; exit 255;;\n"
            + "*'--profile mute'*) exit 255;;\n"
            + "esac\n"
            + "echo 'Starting session'\necho 'Waiting for connections...'\nexec sleep 60").printf (log));

        DBusConnection connection;
        Backends.TunnelBridge bridge;
        try {
            connection = Bus.get_sync (BusType.SESSION);
            bridge = new Backends.TunnelBridge (connection, path_in ("tunnel-bridge.conf"), aws);
            bridge.register ();
        } catch (Error e) {
            error (e.message);
        }
        var client = new Client (Backends.TunnelBridge.BUS_NAME, Backends.TunnelBridge.OBJECT_PATH, Backends.TunnelBridge.BUS_NAME);
        run_for (100);

        sandboxed_as (null);
        client.refused ("ListAwsProfiles", null, "Only Flatpak apps");
        sandboxed_as (CALLER);
        client.refused ("ListAwsProfiles", null, "not allowed");
        sandboxed_as (APP);

        try {
            assert_cmpstr (client.call ("ListAwsProfiles", null).print (false), CompareOperator.EQ, "(['broken', 'mute', 'work'],)");
            client.refused ("OpenSsmTunnel", tunnel_request ("--debug", 5432), "");
            client.refused ("OpenSsmTunnel", tunnel_request ("absent", 5432), "no AWS profile");
            client.refused ("OpenSsmTunnel", tunnel_request ("broken", 5432), "The SSO session has expired");
            client.refused ("OpenSsmTunnel", tunnel_request ("mute", 5432), "The AWS CLI stopped");

            uint32 handle, port;
            client.call ("OpenSsmTunnel", tunnel_request ("work", 5432)).get ("((uu))", out handle, out port);
            assert_cmpint64 ((int64) port, CompareOperator.GT, 1023);
            assert_true ("ssm start-session --target i-0123456789abcdef0" in slurp (log));
            assert_true ("\"localPortNumber\":[\"%u\"]".printf (port) in slurp (log));

            // Another connection cannot close it, even from the same app
            var other = new Client (Backends.TunnelBridge.BUS_NAME, Backends.TunnelBridge.OBJECT_PATH, Backends.TunnelBridge.BUS_NAME);
            other.refused ("Close", new Variant ("(u)", handle), "no such tunnel");
            client.refused ("Close", new Variant ("(u)", handle + 100), "no such tunnel");
            client.call ("Close", new Variant ("(u)", handle));
            wait_until (() => "Closed (%u, 'closed')".printf (handle) in client.signals, "the close");
            client.refused ("Close", new Variant ("(u)", handle), "no such tunnel");

            // Only so many at once
            for (int i = 0; i < Utils.TunnelPolicy.MAX_TUNNELS_PER_APP; i++) {
                other.call ("OpenSsmTunnel", tunnel_request ("work", 5432));
            }
            client.refused ("OpenSsmTunnel", tunnel_request ("work", 5432), "Too many tunnels");

            // A caller that leaves the bus takes its tunnels with it
            other.connection.close_sync ();
            var deadline = get_monotonic_time () + 10 * TimeSpan.SECOND;
            bool reopened = false;
            while (!reopened) {
                try {
                    client.call ("OpenSsmTunnel", tunnel_request ("work", 5432)).get ("((uu))", out handle, out port);
                    reopened = true;
                } catch (Error e) {
                    assert_true (get_monotonic_time () < deadline);
                    run_for (100);
                }
            }
        } catch (Error e) {
            error (e.message);
        }

        // Stopping the bridge ends what is left
        var before = client.signals.length;
        bridge.unregister ();
        wait_until (() => client.signals.length > before, "the last tunnel to end");

        // A missing CLI is reported
        try {
            bridge = new Backends.TunnelBridge (connection, path_in ("tunnel-bridge.conf"), aws);
            bridge.register (false);
            var direct = new Client (connection.unique_name, Backends.TunnelBridge.OBJECT_PATH, Backends.TunnelBridge.BUS_NAME);
            var saved = Environment.get_variable ("PATH");
            Environment.set_variable ("PATH", path_in ("empty"), true);
            direct.refused ("OpenSsmTunnel", tunnel_request ("work", 5432), "Could not start the AWS CLI");
            Environment.set_variable ("PATH", saved, true);
            bridge.unregister ();
        } catch (Error e) {
            error (e.message);
        }
    }

    public void add_bridge_tests () {
        Test.add_func ("/bridges/app", test_app_bridge);
        Test.add_func ("/bridges/tunnel", test_tunnel_bridge);
    }
}
