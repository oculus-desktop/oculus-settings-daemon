/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * Runs one group of tests of the daemon in a world of its own: a private bus that is both the session and the system
 * bus, a temporary home with its own XDG directories, fake programs first on PATH, and settings kept in memory.
 * Each case is a fixture: it gets the fake services on a connection of their own, and afterwards they leave the bus,
 * the settings are reset and the files are removed.
 *
 * Usage: daemon-test GROUP SOURCE_DIR BUILD_PROGRAM...
 */
[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

namespace DaemonTests {
    public string root;
    public string source_dir;
    public string[] programs;
    public FakeBus bus;

    // Never disposed of: that takes the bus down under the connections to it, which ends the process without its
    // coverage being written
    private TestDBus test_bus;

    private const string[] FOLDERS = {
        "home", "home/Desktop", "home/Downloads", "home/Pictures", "config", "data", "cache", "system-flatpak", "bin"
    };

    public delegate bool Check ();

    public string path_in (string name) {
        return Path.build_filename (root, name);
    }

    public void put (string path, string contents, int mode = 0644) {
        DirUtils.create_with_parents (Path.get_dirname (path), 0755);
        try {
            FileUtils.set_contents (path, contents);
        } catch (FileError e) {
            error (e.message);
        }
        FileUtils.chmod (path, mode);
    }

    public string slurp (string path) {
        try {
            string contents;
            FileUtils.get_contents (path, out contents);
            return contents;
        } catch (FileError e) {
            return "";
        }
    }

    /**
     * Initialising a class sets its static variables: do that before a test gives them other values, or the first
     * instance would put the real paths back.
     */
    public void load_classes () {
        Type[] types = {
            typeof (SettingsDaemon.Backends.Bootc), typeof (SettingsDaemon.Backends.GameDriveMigration),
            typeof (SettingsDaemon.Backends.GpuMode), typeof (SettingsDaemon.Backends.InterfaceSettings),
            typeof (SettingsDaemon.Backends.NvidiaSecureBoot), typeof (SettingsDaemon.Backends.ThemeWallpaper),
            typeof (SettingsDaemon.Backends.ThemeFonts)
        };
        foreach (var type in types) {
            type.class_ref ();
        }
    }

    /** A shell script that stands in for a program, first on PATH. */
    public string fake_program (string name, string body) {
        var path = path_in ("bin/" + name);
        put (path, "#!/bin/sh\n" + body + "\n", 0755);
        return path;
    }

    /** Runs the main loop until the condition holds. */
    public void wait_until (Check check, string what, uint seconds = 10) {
        var deadline = get_monotonic_time () + seconds * TimeSpan.SECOND;
        while (!check ()) {
            if (get_monotonic_time () > deadline) {
                error ("Timed out waiting for %s", what);
            }

            if (!MainContext.default ().iteration (false)) {
                Thread.usleep (2000);
            }
        }
    }

    /** Lets whatever is pending happen, for a while. */
    public void run_for (uint milliseconds) {
        var deadline = get_monotonic_time () + milliseconds * TimeSpan.MILLISECOND;
        wait_until (() => get_monotonic_time () > deadline, "time to pass", milliseconds / 1000 + 5);
    }

    private void compile_schemas () {
        var dir = path_in ("schemas");
        DirUtils.create_with_parents (dir, 0755);
        string[] files = {
            Path.build_filename (source_dir, "data", "com.oculusdesktop.settings-daemon.gschema.xml"),
            Path.build_filename (source_dir, "test", "daemon", "schemas", "external.gschema.xml")
        };
        foreach (unowned var file in files) {
            put (Path.build_filename (dir, Path.get_basename (file)), slurp (file));
        }

        try {
            int status;
            Process.spawn_sync (null, { "glib-compile-schemas", dir }, null, SpawnFlags.SEARCH_PATH, null, null, null, out status);
            Process.check_wait_status (status);
        } catch (Error e) {
            error (e.message);
        }
        Environment.set_variable ("GSETTINGS_SCHEMA_DIR", dir, true);
    }

    private void isolate (string group) {
        try {
            root = DirUtils.make_tmp ("settings-daemon-test-XXXXXX");
        } catch (FileError e) {
            error (e.message);
        }

        Environment.set_variable ("HOME", path_in ("home"), true);
        Environment.set_variable ("XDG_CONFIG_HOME", path_in ("config"), true);
        Environment.set_variable ("XDG_DATA_HOME", path_in ("data"), true);
        Environment.set_variable ("XDG_CACHE_HOME", path_in ("cache"), true);
        Environment.set_variable ("FLATPAK_SYSTEM_DIR", path_in ("system-flatpak"), true);
        Environment.set_variable ("PATH", path_in ("bin") + ":" + Environment.get_variable ("PATH"), true);
        // The portal runs as its own process: it sees changes to settings through the key file
        Environment.set_variable ("GSETTINGS_BACKEND", group == "portal" ? "keyfile" : "memory", true);
        Environment.set_variable ("GNOTIFICATION_BACKEND", "freedesktop", true);
        Environment.set_variable ("LC_ALL", "C.UTF-8", true);
        compile_schemas ();
    }

    private void make_folders () {
        foreach (unowned var folder in FOLDERS) {
            DirUtils.create_with_parents (path_in (folder), 0700);
        }
        put (path_in ("config/user-dirs.dirs"),
             "XDG_DESKTOP_DIR=\"$HOME/Desktop\"\nXDG_DOWNLOAD_DIR=\"$HOME/Downloads\"\nXDG_PICTURES_DIR=\"$HOME/Pictures\"\n");
    }

    private void reset_settings () {
        try {
            var source = new SettingsSchemaSource.from_directory (path_in ("schemas"), null, false);
            string[] ids, relocatable;
            source.list_schemas (false, out ids, out relocatable);
            foreach (unowned var id in ids) {
                var schema = source.lookup (id, false);
                var settings = new GLib.Settings.full (schema, null, null);
                foreach (unowned var key in schema.list_keys ()) {
                    settings.reset (key);
                }
            }
        } catch (Error e) {
            error (e.message);
        }
    }

    private void remove_tree (File file) {
        try {
            if (file.query_file_type (FileQueryInfoFlags.NOFOLLOW_SYMLINKS) == FileType.DIRECTORY) {
                var children = file.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
                FileInfo? info;
                while ((info = children.next_file ()) != null) {
                    remove_tree (file.get_child (info.get_name ()));
                }
            }
            file.delete ();
        } catch (Error e) {
            debug ("Leaving %s: %s", file.get_path (), e.message);
        }
    }

    // GLib's keyfile settings backend keeps the folder it made at first: the reset keys stay in it
    private void empty_folder (File folder) {
        try {
            var children = folder.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
            FileInfo? info;
            while ((info = children.next_file ()) != null) {
                if (info.get_name () != "glib-2.0") {
                    remove_tree (folder.get_child (info.get_name ()));
                }
            }
        } catch (Error e) {
            error (e.message);
        }
    }

    /** One case, between a set up and a tear down. */
    private class Case {
        private unowned TestFunc body;
        private bool ready = false;

        public Case (TestFunc body) {
            this.body = body;
        }

        public void set_up () {
            make_folders ();
            bus = new FakeBus (test_bus.get_bus_address ());
            ready = true;
        }

        public void run () {
            body ();
        }

        // GLib also calls this when it frees a case that never ran
        public void tear_down () {
            if (!ready) {
                return;
            }
            ready = false;
            bus.stop ();
            forget_fake_services ();
            reset_settings ();
            // Lets what the case left behind hear of it before its files go
            run_for (100);
            foreach (unowned var folder in FOLDERS) {
                if (!("/" in folder)) {
                    empty_folder (File.new_for_path (path_in (folder)));
                }
            }
        }
    }

    private GenericArray<Case> cases;

    /** Adds a case with the fixture to a suite. */
    public void add_case (TestSuite suite, string name, TestFunc body) {
        var fixture = new Case (body);
        cases.add (fixture);
        suite.add (new TestCase (name, fixture.set_up, (TestFixtureFunc) fixture.run, fixture.tear_down));
    }

    public static int main (string[] args) {
        var group = args[1];
        source_dir = args[2];
        programs = args[3:args.length];

        bool graphical = group == "ui";
        if (graphical && Environment.get_variable ("DISPLAY") == null && Environment.get_variable ("WAYLAND_DISPLAY") == null) {
            print ("No display: skipping\n");
            return 77;
        }

        // The private bus needs it, and a package build may not have it
        if (Environment.find_program_in_path ("dbus-daemon") == null) {
            print ("No dbus-daemon: skipping\n");
            return 77;
        }

        isolate (group);
        make_folders ();

        unowned var display = Environment.get_variable ("DISPLAY");
        var saved_display = display != null ? display.dup () : null;
        test_bus = new TestDBus (TestDBusFlags.NONE);
        test_bus.up ();
        // Never the real system bus
        Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", test_bus.get_bus_address (), true);
        if (saved_display != null) {
            Environment.set_variable ("DISPLAY", saved_display, true);
        }

        string[] test_args = { args[0] };
        unowned string[] remaining = test_args;
        Test.init (ref remaining);
        // Warnings and criticals are what several failure paths do; only errors abort
        Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR);

        load_classes ();
        cases = new GenericArray<Case> ();
        var suite = new TestSuite (group);

        switch (group) {
            case "settings":
                add_settings_tests (suite);
                break;
            case "hardware":
                add_hardware_tests (suite);
                break;
            case "gaming":
                add_gaming_tests (suite);
                break;
            case "updates":
                add_update_tests (suite);
                break;
            case "bridges":
                add_bridge_tests (suite);
                break;
            case "portal":
                add_portal_tests (suite);
                break;
            case "ui":
                Gtk.init ();
                add_ui_tests (suite);
                break;
            default:
                error ("No such group: %s", group);
        }

        TestSuite.get_root ().add_suite ((owned) suite);
        var status = Test.run ();
        test_bus.stop ();
        remove_tree (File.new_for_path (root));
        return status;
    }
}
