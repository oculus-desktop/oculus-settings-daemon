/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * Fake system and session services. They answer from a thread of their own, because the daemon makes some of its
 * calls synchronously.
 */
namespace DaemonTests {
    public delegate void Job () throws Error;

    public class FakeBus : Object {
        public DBusConnection connection;
        private MainContext context = new MainContext ();
        private MainLoop loop;
        private Thread<bool> thread;
        private Mutex mutex = Mutex ();
        private Cond cond = Cond ();

        public FakeBus (string address) {
            loop = new MainLoop (context);
            thread = new Thread<bool> ("fake-services", () => {
                context.push_thread_default ();
                loop.run ();
                return true;
            });

            run (() => {
                connection = new DBusConnection.for_address_sync (
                    address, DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
                );
                connection.exit_on_close = false;
            });
        }

        /** Takes the services off the bus: their names and objects go with the connection. */
        public void stop () {
            run (() => {
                connection.close_sync ();
                loop.quit ();
            });
            thread.join ();
        }

        /** Does something in the services' thread and waits for it. */
        public void run (owned Job job) {
            bool done = false;
            var source = new IdleSource ();
            source.set_callback (() => {
                try {
                    job ();
                } catch (Error e) {
                    error ("Fake service: %s", e.message);
                }
                mutex.lock ();
                done = true;
                cond.signal ();
                mutex.unlock ();
                return Source.REMOVE;
            });
            source.attach (context);

            mutex.lock ();
            while (!done) {
                cond.wait (mutex);
            }
            mutex.unlock ();
        }

        public void later (uint milliseconds, owned SourceFunc function) {
            var source = new TimeoutSource (milliseconds);
            source.set_callback ((owned) function);
            source.attach (context);
        }

        public void own (string name) {
            run (() => {
                connection.call_sync (
                    "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                    new Variant ("(su)", name, 0), null, DBusCallFlags.NONE, -1
                );
            });
        }

        public void release (string name) {
            run (() => {
                connection.call_sync (
                    "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ReleaseName",
                    new Variant ("(s)", name), null, DBusCallFlags.NONE, -1
                );
            });
        }

        public void changed (string path, string iface, string property, Variant value) {
            var builder = new VariantBuilder (VariantType.VARDICT);
            builder.add ("{sv}", property, value);
            try {
                connection.emit_signal (
                    null, path, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                    new Variant ("(s@a{sv}@as)", iface, builder.end (), new Variant.strv ({}))
                );
            } catch (Error e) {
                error (e.message);
            }
        }
    }

    public const string ACCOUNTS_NAME = "org.freedesktop.Accounts";
    public const string USER_PATH = "/org/freedesktop/Accounts/User1000";
    private const string PANTHEON_IFACE = "io.elementary.pantheon.AccountsService";
    private const string DAEMON_IFACE = "io.elementary.SettingsDaemon.AccountsService";

    [DBus (name = "org.freedesktop.Accounts")]
    public class FakeAccountsManager : Object {
        public ObjectPath find_user_by_name (string name) throws DBusError, IOError {
            return new ObjectPath (USER_PATH);
        }
    }

    public class FakeUser : Object, SettingsDaemon.AccountsService {
        private SettingsDaemon.AccountsService.KeyboardLayout[] _layouts = {};
        private SettingsDaemon.AccountsService.XkbOption[] _options = {};
        public SettingsDaemon.AccountsService.KeyboardLayout[] keyboard_layouts {
            owned get { return _layouts; }
            set { _layouts = value; }
        }
        public uint active_keyboard_layout { get; set; }
        public SettingsDaemon.AccountsService.XkbOption[] xkb_options {
            owned get { return _options; }
            set { _options = value; }
        }
        public bool left_handed { get; set; }
        public int accel_profile { get; set; }
        public bool mouse_natural_scroll { get; set; }
        public double mouse_speed { get; set; }
        public int touchpad_click_method { get; set; }
        public bool touchpad_disable_while_typing { get; set; }
        public bool touchpad_edge_scrolling { get; set; }
        public bool touchpad_natural_scroll { get; set; }
        public int touchpad_send_events { get; set; }
        public double touchpad_speed { get; set; }
        public bool touchpad_tap_to_click { get; set; }
        public bool touchpad_two_finger_scrolling { get; set; }
        // Implementations of interface properties are not GObject properties: the setters announce the change
        private int _accent_color = 0;
        public int accent_color {
            get { return _accent_color; }
            set {
                _accent_color = value;
                bus.changed (USER_PATH, DAEMON_IFACE, "AccentColor", new Variant.int32 (value));
            }
        }
        public bool cursor_blink { get; set; }
        public int cursor_blink_time { get; set; }
        public int cursor_blink_timeout { get; set; }
        public int cursor_size { get; set; }
        public bool locate_pointer { get; set; }
        public double text_scaling_factor { get; set; }
        public int picture_options { get; set; }
        private string _primary_color = "";
        private string _document_font = "";
        private string _font = "";
        private string _monospace_font = "";
        public string primary_color { owned get { return _primary_color; } set { _primary_color = value; } }
        public string document_font_name { owned get { return _document_font; } set { _document_font = value; } }
        public string font_name { owned get { return _font; } set { _font = value; } }
        public string monospace_font_name { owned get { return _monospace_font; } set { _monospace_font = value; } }
        public bool orientation_lock { get; set; }
        public bool wingpanel_use_transparency { get; set; }
        public bool wingpanel_show_percentage { get; set; }
        public SettingsDaemon.AccountsService.Coordinates last_coordinates { get; set; }
        public int prefer_dark_schedule { get; set; }
        public double prefer_dark_schedule_from { get; set; }
        public double prefer_dark_schedule_to { get; set; }
        public bool night_light_enabled { get; set; }
        public bool night_light_schedule_automatic { get; set; }
        public double night_light_schedule_from { get; set; }
        public double night_light_schedule_to { get; set; }
        public uint night_light_temperature { get; set; }
    }

    public class FakePantheonUser : Object, Pantheon.AccountsService {
        private int _color_scheme = 0;
        private int _accent_color = 0;
        public int prefers_color_scheme {
            get { return _color_scheme; }
            set {
                _color_scheme = value;
                bus.changed (USER_PATH, PANTHEON_IFACE, "PrefersColorScheme", new Variant.int32 (value));
            }
        }
        public int prefers_accent_color {
            get { return _accent_color; }
            set {
                _accent_color = value;
                bus.changed (USER_PATH, PANTHEON_IFACE, "PrefersAccentColor", new Variant.int32 (value));
            }
        }
    }

    public class FakeAccountsService : Object {
        public FakeUser user = new FakeUser ();
        public FakePantheonUser pantheon = new FakePantheonUser ();

        public FakeAccountsService () {
            bus.run (() => {
                bus.connection.register_object ("/org/freedesktop/Accounts", new FakeAccountsManager ());
                bus.connection.register_object<SettingsDaemon.AccountsService> (USER_PATH, user);
                bus.connection.register_object<Pantheon.AccountsService> (USER_PATH, pantheon);
            });
            bus.own (ACCOUNTS_NAME);
        }

        /** The proxy the daemon makes for one of the user's two interfaces. */
        public T proxy<T> () {
            try {
                var connection = Bus.get_sync (BusType.SYSTEM);
                return connection.get_proxy_sync<T> (ACCOUNTS_NAME, USER_PATH, DBusProxyFlags.GET_INVALIDATED_PROPERTIES);
            } catch (IOError e) {
                error (e.message);
            }
        }
    }

    [DBus (name = "org.freedesktop.Notifications")]
    public class FakeNotifications : Object {
        public class Shown : Object {
            public uint id;
            public string summary;
            public string body;
            public string icon;
            public string[] actions;
            public bool closed = false;
        }

        [DBus (visible = false)]
        public GenericArray<Shown> shown = new GenericArray<Shown> ();
        private uint next_id = 1;

        public string[] get_capabilities () throws DBusError, IOError {
            return { "actions", "body" };
        }

        public uint notify (
            string app_name, uint replaces_id, string app_icon, string summary, string body, string[] actions,
            HashTable<string, Variant> hints, int expire_timeout
        ) throws DBusError, IOError {
            var entry = new Shown () {
                id = replaces_id != 0 ? replaces_id : next_id++,
                summary = summary, body = body, icon = app_icon, actions = actions
            };
            lock (shown) {
                shown.add (entry);
            }
            return entry.id;
        }

        public void close_notification (uint id) throws DBusError, IOError {
            lock (shown) {
                for (int i = 0; i < shown.length; i++) {
                    if (shown[i].id == id) {
                        shown[i].closed = true;
                    }
                }
            }
        }

        [DBus (visible = false)]
        public uint count () {
            lock (shown) {
                return shown.length;
            }
        }

        /** The last notification with this title, or null. */
        [DBus (visible = false)]
        public Shown? find (string summary) {
            lock (shown) {
                for (int i = shown.length - 1; i >= 0; i--) {
                    if (shown[i].summary == summary) {
                        return shown[i];
                    }
                }
            }
            return null;
        }
    }

    // Each is exported once a case; asking again gives it back, as new
    private FakeNotifications? notification_service = null;
    private FakeUPower? upower_service = null;

    public void forget_fake_services () {
        notification_service = null;
        upower_service = null;
    }

    public FakeNotifications fake_notifications () {
        if (notification_service == null) {
            var service = new FakeNotifications ();
            bus.run (() => bus.connection.register_object ("/org/freedesktop/Notifications", service));
            notification_service = service;
        }
        notification_service.shown = new GenericArray<FakeNotifications.Shown> ();
        bus.own ("org.freedesktop.Notifications");
        return notification_service;
    }

    // One for the process: GLib crashes disposing of an application that has notifications out
    private TestApplication? shared_application = null;

    /** An application that can send notifications, without a window system. */
    public class TestApplication : GLib.Application {
        public TestApplication () {
            Object (application_id: "com.oculusdesktop.SettingsDaemonTest", flags: ApplicationFlags.NON_UNIQUE);
        }

        public static TestApplication create () {
            if (shared_application == null) {
                shared_application = new TestApplication ();
                try {
                    shared_application.register (null);
                } catch (Error e) {
                    error (e.message);
                }
            }
            return shared_application;
        }
    }

    [DBus (name = "org.freedesktop.UPower")]
    public class FakeUPower : Object {
        private bool _on_battery = false;
        public bool on_battery { get { return _on_battery; } }
        [DBus (visible = false)]
        internal string[] devices = {};

        public signal void device_added (ObjectPath device);
        public signal void device_removed (ObjectPath device);

        public ObjectPath[] enumerate_devices () throws DBusError, IOError {
            ObjectPath[] paths = {};
            foreach (unowned var device in devices) {
                paths += new ObjectPath (device);
            }
            return paths;
        }

        [DBus (visible = false)]
        public void set_battery (bool value) {
            _on_battery = value;
            bus.changed ("/org/freedesktop/UPower", "org.freedesktop.UPower", "OnBattery", new Variant.boolean (value));
        }
    }

    [DBus (name = "org.freedesktop.UPower.Device")]
    public class FakeDevice : Object {
        public const string IFACE = "org.freedesktop.UPower.Device";

        [DBus (name = "Type")]
        public uint32 device_type { get; set; }
        public string model { owned get; set; default = ""; }
        public uint32 battery_level { get; set; }
        public uint32 warning_level { get; set; }
    }

    public FakeUPower fake_upower () {
        if (upower_service == null) {
            var service = new FakeUPower ();
            bus.run (() => bus.connection.register_object ("/org/freedesktop/UPower", service));
            upower_service = service;
        }
        upower_service.devices = {};
        upower_service.set_battery (false);
        bus.own ("org.freedesktop.UPower");
        return upower_service;
    }

    [DBus (name = "net.hadess.SwitcherooControl")]
    public class FakeSwitcheroo : Object {
        private HashTable<string, Variant>[] _gpus = {};
        [DBus (name = "GPUs")]
        public HashTable<string, Variant>[] gpus { owned get { return _gpus; } }

        [DBus (visible = false)]
        public void add (bool is_default, string[] environment) {
            var gpu = new HashTable<string, Variant> (str_hash, str_equal);
            gpu["Default"] = new Variant.boolean (is_default);
            gpu["Environment"] = new Variant.strv (environment);
            _gpus += gpu;
        }
    }

    public FakeSwitcheroo fake_switcheroo () {
        var service = new FakeSwitcheroo ();
        service.add (true, { "DRI_PRIME", "0" });
        service.add (false, { "DRI_PRIME", "1", "__NV_PRIME_RENDER_OFFLOAD", "1" });
        bus.run (() => bus.connection.register_object ("/net/hadess/SwitcherooControl", service));
        bus.own ("net.hadess.SwitcherooControl");
        return service;
    }

    [DBus (name = "org.gnome.SessionManager")]
    public class FakeSessionManager : Object {
        [DBus (visible = false)]
        internal string[] log = {};

        public uint32 inhibit (string app_id, uint32 xid, string reason, uint32 flags) throws DBusError, IOError {
            log += "inhibit %s %u".printf (app_id, flags);
            return 42;
        }

        public void uninhibit (uint32 cookie) throws DBusError, IOError {
            log += "uninhibit %u".printf (cookie);
        }
    }

    public FakeSessionManager fake_session_manager () {
        var service = new FakeSessionManager ();
        bus.run (() => bus.connection.register_object ("/org/gnome/SessionManager", service));
        bus.own ("org.gnome.SessionManager");
        return service;
    }

    [DBus (name = "org.freedesktop.login1.Manager")]
    public class FakeLogin : Object {
        [DBus (visible = false)]
        public int reboots = 0;

        public void reboot (bool interactive) throws DBusError, IOError {
            reboots++;
        }
    }

    public FakeLogin fake_login () {
        var service = new FakeLogin ();
        bus.run (() => bus.connection.register_object ("/org/freedesktop/login1", service));
        bus.own ("org.freedesktop.login1");
        return service;
    }

    /** Makes settings:// links open a script that records them. Returns the record. */
    public string fake_settings_handler () {
        var record = path_in ("opened-uris");
        var script = fake_program ("fake-settings", "echo \"$1\" >> '%s'".printf (record));
        put (path_in ("data/applications/fake-settings.desktop"),
             "[Desktop Entry]\nType=Application\nName=Fake Settings\nExec=%s %%u\nMimeType=x-scheme-handler/settings;x-scheme-handler/appstream;\n".printf (script));
        put (path_in ("config/mimeapps.list"),
             "[Default Applications]\nx-scheme-handler/settings=fake-settings.desktop\nx-scheme-handler/appstream=fake-settings.desktop\n");
        return record;
    }
}
