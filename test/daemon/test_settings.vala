/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon;

namespace DaemonTests {
    private void test_keyboard () {
        var accounts = new FakeAccountsService ();
        accounts.user.keyboard_layouts = { { "xkb", "de" }, { "xkb", "us" } };
        accounts.user.active_keyboard_layout = 1;
        accounts.user.xkb_options = { { "caps:escape" } };

        var settings = new GLib.Settings ("org.gnome.desktop.input-sources");
        var proxy = accounts.proxy<SettingsDaemon.AccountsService> ();
        var backend = new Backends.KeyboardSettings (proxy);

        // A user without layouts of their own gets the ones initial setup stored
        assert_cmpstr (settings.get_value ("sources").print (false), CompareOperator.EQ, "[('xkb', 'de'), ('xkb', 'us')]");
        assert_cmpint64 ((int64) settings.get_uint ("current"), CompareOperator.EQ, 1);
        assert_cmpstr (settings.get_strv ("xkb-options")[0], CompareOperator.EQ, "caps:escape");

        // Later changes go the other way
        settings.set_value ("sources", new Variant.parsed ("[('xkb', 'fr')]"));
        settings.set_uint ("current", 0);
        settings.set_strv ("xkb-options", { "compose:ralt", "caps:none" });
        wait_until (() => accounts.user.keyboard_layouts.length == 1 && accounts.user.xkb_options.length == 2, "layouts");
        assert_cmpstr (accounts.user.keyboard_layouts[0].name, CompareOperator.EQ, "fr");
        assert_cmpint64 ((int64) accounts.user.active_keyboard_layout, CompareOperator.EQ, 0);
        assert_cmpstr (accounts.user.xkb_options[1].option, CompareOperator.EQ, "caps:none");

        backend = null;
    }

    private void test_mouse () {
        var accounts = new FakeAccountsService ();
        accounts.user.left_handed = true;
        var mouse = new GLib.Settings ("org.gnome.desktop.peripherals.mouse");
        var touchpad = new GLib.Settings ("org.gnome.desktop.peripherals.touchpad");
        var user = accounts.proxy<SettingsDaemon.AccountsService> ();
        var backend = new Backends.MouseSettings (user);

        // The installer's left-handed choice is applied to the session
        assert_true (mouse.get_boolean ("left-handed"));
        assert_true (accounts.user.touchpad_tap_to_click == touchpad.get_boolean ("tap-to-click"));

        mouse.set_double ("speed", 0.5);
        mouse.set_boolean ("natural-scroll", true);
        wait_until (() => accounts.user.mouse_speed == 0.5 && accounts.user.mouse_natural_scroll, "mouse");

        touchpad.set_double ("speed", -0.25);
        touchpad.set_boolean ("tap-to-click", true);
        touchpad.set_enum ("click-method", 2);
        wait_until (() => accounts.user.touchpad_speed == -0.25 && accounts.user.touchpad_click_method == 2, "touchpad");
        assert_true (accounts.user.touchpad_tap_to_click);

        backend = null;
    }

    private void test_night_light () {
        var accounts = new FakeAccountsService ();
        var settings = new GLib.Settings ("org.gnome.settings-daemon.plugins.color");
        var user = accounts.proxy<SettingsDaemon.AccountsService> ();
        var backend = new Backends.NightLightSettings (user);
        assert_cmpint64 ((int64) accounts.user.night_light_temperature, CompareOperator.EQ, 2700);

        settings.set_uint ("night-light-temperature", 4000);
        settings.set_boolean ("night-light-enabled", true);
        settings.set_double ("night-light-schedule-from", 21.5);
        wait_until (() => accounts.user.night_light_temperature == 4000 && accounts.user.night_light_enabled
                    && accounts.user.night_light_schedule_from == 21.5, "night light");

        backend = null;
    }

    private void test_interface () {
        var accounts = new FakeAccountsService ();
        var iface = new GLib.Settings ("org.gnome.desktop.interface");
        var background = new GLib.Settings ("org.gnome.desktop.background");
        var schedule = new GLib.Settings ("io.elementary.settings-daemon.prefers-color-scheme");
        var wingpanel = new GLib.Settings ("io.elementary.desktop.wingpanel");
        var power = new GLib.Settings ("io.elementary.panel.power");
        var greeter = path_in ("greeter");
        Backends.InterfaceSettings.OCULUS_GREETER_WALLPAPER_DIR = greeter;

        var user = accounts.proxy<SettingsDaemon.AccountsService> ();
        var backend = new Backends.InterfaceSettings (user);
        assert_true (accounts.user.cursor_size == iface.get_int ("cursor-size"));
        assert_true (accounts.user.font_name == iface.get_string ("font-name"));
        assert_true (accounts.user.wingpanel_use_transparency);
        assert_false (accounts.user.wingpanel_show_percentage);

        iface.set_int ("cursor-size", 48);
        iface.set_double ("text-scaling-factor", 1.25);
        iface.set_string ("monospace-font-name", "Mono 11");
        background.set_string ("primary-color", "#112233");
        schedule.set_value ("last-coordinates", new Variant ("(dd)", 51.5, -0.1));
        power.set_boolean ("show-percentage", true);
        wait_until (() => accounts.user.cursor_size == 48 && accounts.user.wingpanel_show_percentage, "interface");
        wait_until (() => accounts.user.last_coordinates.latitude == 51.5, "coordinates");
        assert_cmpfloat (accounts.user.text_scaling_factor, CompareOperator.EQ, 1.25);
        assert_cmpstr (accounts.user.monospace_font_name, CompareOperator.EQ, "Mono 11");
        assert_cmpstr (accounts.user.primary_color, CompareOperator.EQ, "#112233");
        wingpanel.set_boolean ("use-transparency", false);
        wait_until (() => !accounts.user.wingpanel_use_transparency, "transparency");

        // The greeter's copy of the wallpaper
        var copy = Path.build_filename (greeter, Environment.get_user_name ());
        var picture = path_in ("wallpaper.jpg");
        put (picture, "first");
        // Nothing is made when the image did not create the folder
        background.set_string ("picture-uri", File.new_for_path (picture).get_uri ());
        run_for (100);
        assert_false (FileUtils.test (greeter, FileTest.EXISTS));

        // A folder of the old layout is replaced by the file
        put (Path.build_filename (copy, "nested", "old.jpg"), "old");
        put (picture, "second");
        background.set_string ("picture-uri", "file://" + path_in ("other.jpg"));
        put (path_in ("other.jpg"), "third");
        background.set_string ("picture-uri", File.new_for_path (picture).get_uri ());
        wait_until (() => FileUtils.test (copy, FileTest.IS_REGULAR), "the greeter wallpaper");
        assert_cmpstr (slurp (copy), CompareOperator.EQ, "second");
        Posix.Stat info;
        assert_cmpint (Posix.stat (copy, out info), CompareOperator.EQ, 0);
        assert_cmpint64 ((int64) ((info.st_mode & 0777)), CompareOperator.EQ, 0604);

        // A wallpaper that is gone takes the copy with it
        background.set_string ("picture-uri", "file://" + path_in ("missing.jpg"));
        wait_until (() => !FileUtils.test (copy, FileTest.EXISTS), "the copy to go");

        backend = null;
    }

    private void save_picture (string path, uint32 rgba, int size) {
        var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, size, size);
        pixbuf.fill (rgba);
        try {
            pixbuf.save (path, "jpeg", "quality", "100");
        } catch (Error e) {
            error (e.message);
        }
    }

    private void test_accent_color () {
        var accounts = new FakeAccountsService ();
        var iface = new GLib.Settings ("org.gnome.desktop.interface");
        var background = new GLib.Settings ("org.gnome.desktop.background");
        var mine = new GLib.Settings ("io.elementary.settings-daemon.interface");
        iface.set_string ("gtk-theme", "io.elementary.stylesheet.blueberry");
        accounts.pantheon.prefers_accent_color = 4;

        var pantheon = accounts.proxy<Pantheon.AccountsService> ();
        var user = accounts.proxy<SettingsDaemon.AccountsService> ();
        var backend = new Backends.AccentColorManager (pantheon, user);
        assert_cmpstr (iface.get_string ("gtk-theme"), CompareOperator.EQ, "io.elementary.stylesheet.lime");
        assert_cmpint (accounts.user.accent_color, CompareOperator.EQ, 4);
        assert_cmpstr (mine.get_string ("accent-color"), CompareOperator.EQ, "green");

        // Choosing a color in Settings goes through AccountsService and back to the stylesheet
        mine.set_string ("accent-color", "purple");
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.grape", "grape");
        assert_cmpint (accounts.pantheon.prefers_accent_color, CompareOperator.EQ, 7);
        assert_cmpint (accounts.user.accent_color, CompareOperator.EQ, 7);

        // Stained Glass is a second stylesheet for each color, and follows the color
        mine.set_string ("theme", "stained-glass");
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.grape-glass", "grape glass");
        mine.set_string ("accent-color", "mint");
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.mint-glass", "mint glass");
        mine.set_string ("theme", "tokyo");
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.mint-tokyo", "mint tokyo");
        mine.set_string ("theme", "watson");
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.mint", "mint again");
        mine.set_string ("accent-color", "purple");
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.grape", "grape again");

        // Automatic: the closest color to the wallpaper
        var picture = path_in ("orange.jpg");
        save_picture (picture, 0xffa154ffu, 40);
        background.set_enum ("picture-options", 2);
        background.set_string ("picture-uri", File.new_for_path (picture).get_uri ());
        mine.set_string ("accent-color", "automatic");
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.orange", "orange from the picture");

        // A picture too small to sample one pixel in a hundred of still gives a color
        var small = path_in ("small.jpg");
        save_picture (small, 0x667885ffu, 4);
        background.set_string ("picture-uri", File.new_for_path (small).get_uri ());
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.slate", "slate from a small picture");

        // A picture that names its color wins over its pixels
        var tagged = path_in ("tagged.jpg");
        save_picture (tagged, 0xffa154ffu, 40);
        try {
            GExiv2.Metadata.try_register_xmp_namespace ("http://ns.adobe.com/xap/1.0/", "xmp");
            var metadata = new GExiv2.Metadata ();
            metadata.open_path (tagged);
            metadata.try_set_tag_string ("Xmp.xmp.io.elementary.AccentColor", "Pink");
            metadata.save_file (tagged);
        } catch (Error e) {
            error (e.message);
        }
        background.set_string ("picture-uri", File.new_for_path (tagged).get_uri ());
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.bubblegum", "the tagged color");

        // No wallpaper, or one that cannot be read: the background color decides
        background.set_string ("primary-color", "#8a715e");
        background.set_enum ("picture-options", 0);
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.cocoa", "cocoa");
        background.set_enum ("picture-options", 2);
        background.set_string ("primary-color", "#28bca3");
        background.set_string ("picture-uri", "not a uri");
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.mint", "mint");
        background.set_string ("primary-color", "#f9c440");
        background.set_string ("picture-uri", "file://" + path_in ("no-such.jpg"));
        wait_until (() => iface.get_string ("gtk-theme") == "io.elementary.stylesheet.banana", "banana");

        // Someone else's theme is left alone, and an impossible color changes nothing
        iface.set_string ("gtk-theme", "Adwaita");
        mine.set_string ("theme", "stained-glass");
        accounts.pantheon.prefers_accent_color = 1;
        wait_until (() => accounts.user.accent_color == 1, "red");
        assert_cmpstr (iface.get_string ("gtk-theme"), CompareOperator.EQ, "Adwaita");
        accounts.pantheon.prefers_accent_color = 99;
        run_for (200);
        assert_cmpint (accounts.user.accent_color, CompareOperator.EQ, 1);
        assert_cmpstr (mine.get_string ("accent-color"), CompareOperator.EQ, "red");

        // A session that starts with Stained Glass chosen gets its stylesheet at once
        backend = null;
        accounts.pantheon.prefers_accent_color = 1;
        wait_until (() => pantheon.prefers_accent_color == 1, "red again");
        run_for (100);
        iface.set_string ("gtk-theme", "io.elementary.stylesheet.blueberry");
        backend = new Backends.AccentColorManager (pantheon, user);
        assert_cmpstr (iface.get_string ("gtk-theme"), CompareOperator.EQ, "io.elementary.stylesheet.strawberry-glass");
        mine.reset ("theme");

        backend = null;
    }

    private void test_theme_wallpaper () {
        var mine = new GLib.Settings ("io.elementary.settings-daemon.interface");
        var background = new GLib.Settings ("org.gnome.desktop.background");
        var folder = path_in ("backgrounds");
        Backends.ThemeWallpaper.BACKGROUNDS_DIR = folder;
        foreach (unowned var name in new string[] { "watson", "tokyo" }) {
            put (Path.build_filename (folder, "oculus-%s-day.jpg".printf (name)), name);
            put (Path.build_filename (folder, "oculus-%s-night.jpg".printf (name)), name);
        }

        mine.set_string ("theme", "tokyo");
        background.set_string ("picture-uri", "file:///mine.jpg");
        var backend = new Backends.ThemeWallpaper ();

        // Starting a session with a theme already chosen leaves the picture alone, and so does choosing it again
        mine.set_string ("theme", "tokyo");
        run_for (100);
        assert_cmpstr (background.get_string ("picture-uri"), CompareOperator.EQ, "file:///mine.jpg");

        background.set_enum ("picture-options", 0);
        mine.set_string ("theme", "watson");
        var day = File.new_for_path (Path.build_filename (folder, "oculus-watson-day.jpg")).get_uri ();
        var night = File.new_for_path (Path.build_filename (folder, "oculus-watson-night.jpg")).get_uri ();
        wait_until (() => background.get_string ("picture-uri-dark") == night, "Watson's wallpaper");
        assert_cmpstr (background.get_string ("picture-uri"), CompareOperator.EQ, day);
        assert_cmpstr (background.get_string ("picture-options"), CompareOperator.EQ, "zoom");

        // Without the pictures of a theme, what is there stays
        mine.set_string ("theme", "stained-glass");
        run_for (100);
        assert_cmpstr (background.get_string ("picture-uri"), CompareOperator.EQ, day);

        backend = null;
        mine.reset ("theme");
    }

    private void test_theme_fonts () {
        var mine = new GLib.Settings ("io.elementary.settings-daemon.interface");
        var iface = new GLib.Settings ("org.gnome.desktop.interface");
        mine.set_string ("theme", "watson");
        iface.set_string ("font-name", "Mine 12");
        var backend = new Backends.ThemeFonts ();

        // Between the other themes a chosen font stays
        mine.set_string ("theme", "stained-glass");
        run_for (100);
        assert_cmpstr (iface.get_string ("font-name"), CompareOperator.EQ, "Mine 12");

        mine.set_string ("theme", "tokyo");
        wait_until (() => iface.get_string ("monospace-font-name") == "JetBrains Mono 10", "Tokyo's fonts");
        assert_cmpstr (iface.get_string ("font-name"), CompareOperator.EQ, "JetBrains Mono 9");
        assert_cmpstr (iface.get_string ("document-font-name"), CompareOperator.EQ, "JetBrains Mono 10");

        // Leaving it puts the desktop's own back
        mine.set_string ("theme", "watson");
        wait_until (() => iface.get_user_value ("monospace-font-name") == null, "the desktop's fonts");
        assert_null (iface.get_user_value ("font-name"));
        assert_null (iface.get_user_value ("document-font-name"));

        // Someone already on Tokyo moves off its earlier fonts when the session starts, but keeps one they chose
        backend = null;
        mine.set_string ("theme", "tokyo");
        iface.set_string ("font-name", "Adwaita Sans 9");
        iface.set_string ("document-font-name", "Mine 12");
        backend = new Backends.ThemeFonts ();
        assert_cmpstr (iface.get_string ("font-name"), CompareOperator.EQ, "JetBrains Mono 9");
        assert_cmpstr (iface.get_string ("document-font-name"), CompareOperator.EQ, "Mine 12");

        backend = null;
        iface.reset ("font-name");
        iface.reset ("document-font-name");
        mine.reset ("theme");
    }

    private void test_time_window () {
        // A night that runs over midnight
        assert_true (Backends.PrefersColorSchemeSettings.is_in_time_window (21, 20, 6));
        assert_true (Backends.PrefersColorSchemeSettings.is_in_time_window (3, 20, 6));
        assert_false (Backends.PrefersColorSchemeSettings.is_in_time_window (12, 20, 6));
        // A window within one day
        assert_true (Backends.PrefersColorSchemeSettings.is_in_time_window (12, 9, 17));
        assert_false (Backends.PrefersColorSchemeSettings.is_in_time_window (8, 9, 17));
        assert_cmpfloat (Backends.PrefersColorSchemeSettings.date_time_double (new DateTime.utc (2026, 1, 1, 13, 30, 0)), CompareOperator.EQ, 13.5);
    }

    private void test_sun () {
        double sunrise, sunset;
        // London at midsummer, in UTC: sunrise about 03:43, sunset about 20:21
        var midsummer = new DateTime.utc (2026, 6, 21, 12, 0, 0);
        assert_true (Utils.SunriseSunsetCalculator.get_sunrise_and_sunset (midsummer, 51.5, -0.13, out sunrise, out sunset));
        assert_cmpfloat (Math.fabs (sunrise - 3.72), CompareOperator.LT, 0.1);
        assert_cmpfloat (Math.fabs (sunset - 20.35), CompareOperator.LT, 0.1);

        assert_false (Utils.SunriseSunsetCalculator.get_sunrise_and_sunset (midsummer, 91, 0, out sunrise, out sunset));
        assert_cmpfloat (sunrise, CompareOperator.EQ, -1.0);
        assert_cmpfloat (sunset, CompareOperator.EQ, -1.0);
        assert_false (Utils.SunriseSunsetCalculator.get_sunrise_and_sunset (midsummer, 0, 181, out sunrise, out sunset));
    }

    private void test_dark_schedule () {
        var accounts = new FakeAccountsService ();
        var settings = new GLib.Settings ("io.elementary.settings-daemon.prefers-color-scheme");
        var iface = new GLib.Settings ("org.gnome.desktop.interface");
        var now = new DateTime.now_local ();
        var hour = Backends.PrefersColorSchemeSettings.date_time_double (now);
        settings.set_double ("prefer-dark-schedule-from", Math.fmod (hour + 23, 24));
        settings.set_double ("prefer-dark-schedule-to", Math.fmod (hour + 1, 24));

        var pantheon = accounts.proxy<Pantheon.AccountsService> ();
        var backend = new Backends.PrefersColorSchemeSettings (pantheon);
        settings.set_string ("prefer-dark-schedule", "manual");
        wait_until (() => accounts.pantheon.prefers_color_scheme == 1, "dark inside the schedule");
        assert_cmpstr (settings.get_string ("color-scheme"), CompareOperator.EQ, "prefer-dark");
        assert_cmpstr (iface.get_string ("color-scheme"), CompareOperator.EQ, "prefer-dark");

        // Turning dark off during the night snoozes the schedule instead of being undone
        settings.set_string ("color-scheme", "no-preference");
        wait_until (() => accounts.pantheon.prefers_color_scheme == 0, "light");
        assert_true (settings.get_boolean ("prefer-dark-schedule-snoozed"));
        run_for (1300);
        assert_cmpstr (settings.get_string ("color-scheme"), CompareOperator.EQ, "no-preference");

        // The snooze ends when the schedule agrees with the user again
        settings.set_double ("prefer-dark-schedule-from", Math.fmod (hour + 2, 24));
        settings.set_double ("prefer-dark-schedule-to", Math.fmod (hour + 3, 24));
        wait_until (() => !settings.get_boolean ("prefer-dark-schedule-snoozed"), "the snooze to end");

        settings.set_boolean ("prefer-dark-schedule-snoozed", true);
        settings.set_string ("prefer-dark-schedule", "disabled");
        wait_until (() => !settings.get_boolean ("prefer-dark-schedule-snoozed"), "disabling");

        // Sunset to sunrise follows the sun at the last known place
        settings.set_value ("last-coordinates", new Variant ("(dd)", 0.0, 0.0));
        double sunrise, sunset;
        assert_true (Utils.SunriseSunsetCalculator.get_sunrise_and_sunset (now, 0, 0, out sunrise, out sunset));
        var night = Backends.PrefersColorSchemeSettings.is_in_time_window (hour, sunset, sunrise);
        settings.set_string ("color-scheme", night ? "no-preference" : "prefer-dark");
        settings.set_boolean ("prefer-dark-schedule-snoozed", false);
        settings.set_string ("prefer-dark-schedule", "sunset-to-sunrise");
        var sun_backend = new Backends.PrefersColorSchemeSettings (pantheon);
        wait_until (() => settings.get_string ("color-scheme") == (night ? "prefer-dark" : "no-preference"), "the sun");

        settings.set_string ("prefer-dark-schedule", "disabled");
        backend = null;
        sun_backend = null;
    }

    [DBus (name = "org.freedesktop.systemd1.Manager")]
    public class FakeSystemd : Object {
        [DBus (visible = false)]
        public string state = "disabled";
        [DBus (visible = false)]
        internal string[] log = {};

        public string get_unit_file_state (string unit) throws DBusError, IOError {
            log += "state " + unit;
            return state;
        }

        public void enable_unit_files (string[] units, bool runtime, bool replace) throws DBusError, IOError {
            log += "enable " + units[0];
            state = "enabled";
        }

        public void start_unit (string name, string mode) throws DBusError, IOError {
            log += "start " + name;
        }
    }

    private void test_housekeeping () {
        var systemd = new FakeSystemd ();
        bus.run (() => bus.connection.register_object ("/org/freedesktop/systemd1", systemd));
        bus.own ("org.freedesktop.systemd1");
        var settings = new GLib.Settings ("io.elementary.settings-daemon.housekeeping");
        var config = path_in ("config/user-tmpfiles.d/com.oculusdesktop.settings-daemon.downloads-folder.conf");

        var backend = new Backends.Housekeeping ();
        run_for (200);
        // Nothing to clean up: no file, and the timer is left alone
        assert_false (FileUtils.test (config, FileTest.EXISTS));
        assert_cmpint (systemd.log.length, CompareOperator.EQ, 0);

        settings.set_boolean ("cleanup-downloads-folder", true);
        wait_until (() => "start systemd-tmpfiles-clean.timer" in systemd.log, "the timer");
        assert_true ("enable systemd-tmpfiles-clean.timer" in systemd.log);
        var downloads = "e \"%s\" - - - 30d".printf (path_in ("home/Downloads"));
        wait_until (() => slurp (config) == downloads, "the downloads rule");

        settings.set_boolean ("cleanup-screenshots-folder", true);
        settings.set_boolean ("cleanup-temp-folder", true);
        settings.set_boolean ("cleanup-trash-folder", true);
        settings.set_int ("old-files-age", 7);
        wait_until (() => slurp (config).split ("\n").length == 5 && slurp (config).has_suffix ("7d"), "every rule");
        var text = slurp (config);
        assert_true (("\"%s\" - - - 7d".printf (path_in ("home/Pictures/Screenshots"))) in text);
        assert_true (("\"%s\" - - - 7d".printf (Environment.get_tmp_dir ())) in text);
        assert_true (("\"%s\" - - - 7d".printf (path_in ("data/Trash/files"))) in text);
        assert_true (("\"%s\" - - - 7d".printf (path_in ("data/Trash/info"))) in text);

        // Changes in quick succession leave the file as the last one says, whichever write would have ended last
        for (var round = 0; round < 200; round++) {
            settings.set_int ("old-files-age", 30);
            settings.set_boolean ("cleanup-temp-folder", false);
            settings.set_boolean ("cleanup-temp-folder", true);
            settings.set_int ("old-files-age", 7);
            run_for (5);
            assert_true (slurp (config) == text);
            settings.set_int ("old-files-age", 30);
            settings.set_int ("old-files-age", 0);
            run_for (5);
            assert_false (FileUtils.test (config, FileTest.EXISTS));
            settings.set_int ("old-files-age", 7);
            wait_until (() => slurp (config) == text, "the rules to come back");
        }

        // An age of nothing would delete everything: it turns the cleanup off
        settings.set_int ("old-files-age", 0);
        wait_until (() => !FileUtils.test (config, FileTest.EXISTS), "the rules to go");

        // Settings that are already on when the daemon starts
        settings.set_int ("old-files-age", 3);
        run_for (300);
        var before = systemd.log.length;
        var again = new Backends.Housekeeping ();
        wait_until (() => systemd.log.length > before, "the state to be read");
        run_for (200);
        assert_false ("enable" in systemd.log[systemd.log.length - 1]);

        settings.reset ("cleanup-downloads-folder");
        settings.reset ("cleanup-screenshots-folder");
        settings.reset ("cleanup-temp-folder");
        settings.reset ("cleanup-trash-folder");
        run_for (300);
        backend = null;
        again = null;
    }

    private void test_session () {
        var cmdline = path_in ("cmdline");
        Utils.proc_cmdline_path = cmdline;
        Utils.ostree_booted_path = path_in ("ostree-booted");

        put (cmdline, "root=UUID=1 quiet\n");
        assert_false (Utils.is_running_in_demo_mode ());
        assert_false (Utils.is_sysupdate ());
        assert_false (Utils.is_bootc ());

        string[] live = { "boot=casper quiet", "boot=live", "rd.live.image quiet" };
        foreach (unowned var line in live) {
            put (cmdline, line + "\n");
            assert_true (Utils.is_running_in_demo_mode ());
        }

        put (cmdline, "mount.usr=dissect\n");
        assert_true (Utils.is_sysupdate ());
        put (path_in ("ostree-booted"), "");
        assert_true (Utils.is_bootc ());

        // When the command line cannot be read, neither is assumed
        Utils.proc_cmdline_path = path_in ("no-cmdline");
        assert_false (Utils.is_running_in_demo_mode ());
        assert_false (Utils.is_sysupdate ());
    }

    public void add_settings_tests (TestSuite suite) {
        add_case (suite, "keyboard", test_keyboard);
        add_case (suite, "mouse", test_mouse);
        add_case (suite, "night-light", test_night_light);
        add_case (suite, "interface", test_interface);
        add_case (suite, "accent-color", test_accent_color);
        add_case (suite, "theme-wallpaper", test_theme_wallpaper);
        add_case (suite, "theme-fonts", test_theme_fonts);
        add_case (suite, "time-window", test_time_window);
        add_case (suite, "sun", test_sun);
        add_case (suite, "dark-schedule", test_dark_schedule);
        add_case (suite, "housekeeping", test_housekeeping);
        add_case (suite, "session", test_session);
    }
}
