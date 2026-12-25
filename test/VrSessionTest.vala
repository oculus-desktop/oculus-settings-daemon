/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// The idle inhibitor held while a VR headset is connected, with a fake server and session manager on a private bus.

[DBus (name = "io.github.wivrn.Server")]
public class FakeServer : Object {
    public bool headset_connected { get; set; }
}

[DBus (name = "org.gnome.SessionManager")]
public class FakeSessionManager : Object {
    private StringBuilder calls = new StringBuilder ();
    private uint32 last = 0;

    public uint32 inhibit (string app_id, uint32 toplevel_xid, string reason, uint32 flags) throws Error {
        lock (calls) {
            calls.append_printf ("inhibit %s %u %u\n", app_id, flags, ++last);
            return last;
        }
    }

    public void uninhibit (uint32 cookie) throws Error {
        lock (calls) {
            calls.append_printf ("uninhibit %u\n", cookie);
        }
    }

    [DBus (visible = false)]
    public string log () {
        lock (calls) {
            return calls.str;
        }
    }
}

/* One of the fakes on a connection and thread of its own: the daemon calls the session manager and blocks */
private class Peer : Object {
    private DBusConnection connection;
    private MainContext context = new MainContext ();
    private MainLoop loop;
    private Thread<void> thread;
    private AsyncQueue<bool> ready = new AsyncQueue<bool> ();
    private string name;
    private string path;

    public delegate uint Register (DBusConnection connection, string path) throws IOError;

    public Peer (string address, string name, string path, Register register) {
        this.name = name;
        this.path = path;
        loop = new MainLoop (context);
        context.push_thread_default ();
        try {
            connection = new DBusConnection.for_address_sync (
                address, DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
            );
            connection.exit_on_close = false;
            register (connection, path);
            connection.call_sync (
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1
            );
        } catch (Error e) {
            error (e.message);
        }
        context.pop_thread_default ();
        thread = new Thread<void> (name, () => {
            context.push_thread_default ();
            loop.run ();
            context.pop_thread_default ();
        });
    }

    // Vala's exporter doesn't announce changes
    public void changed (string property, Variant value) {
        var values = new VariantBuilder (new VariantType ("a{sv}"));
        values.add ("{sv}", property, value);
        string[] invalidated = {};
        try {
            connection.emit_signal (null, path, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                    new Variant ("(s@a{sv}^as)", name, values.end (), invalidated));
        } catch (Error e) {
            error (e.message);
        }
    }

    public void stop () {
        if (thread == null) {
            return;
        }
        try {
            connection.close_sync ();
        } catch (Error e) {
            error (e.message);
        }
        var quit = new IdleSource ();
        quit.set_callback (() => {
            loop.quit ();
            return Source.REMOVE;
        });
        quit.attach (context);
        thread.join ();
        thread = null;
    }
}

private TestDBus bus;

public class VrSessionTest : Object {
    private FakeServer server;
    private FakeSessionManager manager;
    private Peer server_peer;
    private Peer manager_peer;
    private SettingsDaemon.Backends.VrSession? session;

    public void set_up () {
        server = new FakeServer ();
        manager = new FakeSessionManager ();
        server_peer = new Peer (bus.get_bus_address (), "io.github.wivrn.Server", "/io/github/wivrn/Server",
                                (connection, path) => connection.register_object (path, server));
        manager_peer = new Peer (bus.get_bus_address (), "org.gnome.SessionManager", "/org/gnome/SessionManager",
                                 (connection, path) => connection.register_object (path, manager));
    }

    // GLib also calls this when it frees a case, one that never ran included
    public void tear_down () {
        if (server_peer == null) {
            return;
        }
        if (session != null) {
            unowned var weak = session;
            session.add_weak_pointer (&weak);
            settle ();
            session = null;
            assert_null (weak);
        }
        server_peer.stop ();
        manager_peer.stop ();
        server_peer = manager_peer = null;
        settle ();
    }

    private static void settle (uint ms = 200) {
        var loop = new MainLoop ();
        Timeout.add (ms, () => {
            loop.quit ();
            return Source.REMOVE;
        });
        loop.run ();
    }

    private void wait_for_log (string expected) {
        var deadline = get_monotonic_time () + 10 * TimeSpan.SECOND;
        while (manager.log () != expected && get_monotonic_time () < deadline) {
            settle (20);
        }
        assert_cmpstr (manager.log (), CompareOperator.EQ, expected);
    }

    private void connect_headset (bool connected) {
        server.headset_connected = connected;
        server_peer.changed ("HeadsetConnected", connected);
    }

    private const string HELD = "inhibit com.oculusdesktop.settings-daemon 8 1\n";

    public void holds_while_connected () {
        session = new SettingsDaemon.Backends.VrSession ();
        settle ();
        assert_cmpstr (manager.log (), CompareOperator.EQ, "");

        connect_headset (true);
        wait_for_log (HELD);
        // Another change while connected asks for no second one
        connect_headset (true);
        settle ();
        assert_cmpstr (manager.log (), CompareOperator.EQ, HELD);

        connect_headset (false);
        wait_for_log (HELD + "uninhibit 1\n");
    }

    public void holds_for_a_headset_already_connected () {
        server.headset_connected = true;
        session = new SettingsDaemon.Backends.VrSession ();
        wait_for_log (HELD);
    }

    public void lets_go_when_the_server_leaves () {
        server.headset_connected = true;
        session = new SettingsDaemon.Backends.VrSession ();
        wait_for_log (HELD);
        server_peer.stop ();
        wait_for_log (HELD + "uninhibit 1\n");
    }

    public void carries_on_without_a_session_manager () {
        manager_peer.stop ();
        session = new SettingsDaemon.Backends.VrSession ();
        settle ();
        connect_headset (true);
        connect_headset (false);
        settle ();
        assert_cmpstr (manager.log (), CompareOperator.EQ, "");
    }
}

int main (string[] args) {
    if (Environment.find_program_in_path ("dbus-daemon") == null) {
        return 77;
    }
    Test.init (ref args);
    bus = new TestDBus (TestDBusFlags.NONE);
    bus.up ();
    // Nothing here may reach the system's own bus either
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus.get_bus_address (), true);

    var test = new VrSessionTest ();
    var suite = new TestSuite ("vr-session");
    suite.add (new TestCase ("holds-while-connected", test.set_up,
                             (TestFixtureFunc) test.holds_while_connected, test.tear_down));
    suite.add (new TestCase ("already-connected", test.set_up,
                             (TestFixtureFunc) test.holds_for_a_headset_already_connected, test.tear_down));
    suite.add (new TestCase ("server-leaves", test.set_up,
                             (TestFixtureFunc) test.lets_go_when_the_server_leaves, test.tear_down));
    suite.add (new TestCase ("no-session-manager", test.set_up,
                             (TestFixtureFunc) test.carries_on_without_a_session_manager, test.tear_down));
    TestSuite.get_root ().add_suite ((owned) suite);

    var status = Test.run ();
    // Leaving without waiting for the session connection, which the library keeps
    bus.stop ();
    Process.exit (status);
}
