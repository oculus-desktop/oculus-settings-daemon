/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * A theme brings its wallpaper: choosing one sets its day and night pictures, over whatever was there. Nothing is
 * remembered or put back. Starting a session is not choosing, so a picture picked afterwards stays.
 */
public class SettingsDaemon.Backends.ThemeWallpaper : Object {
    // Where oculus-wallpapers installs them
    internal static string BACKGROUNDS_DIR = "/usr/share/backgrounds";

    private Settings interface_settings;
    private Settings background_settings;
    private string theme;

    construct {
        interface_settings = new Settings ("io.elementary.settings-daemon.interface");
        background_settings = new Settings ("org.gnome.desktop.background");
        theme = interface_settings.get_string ("theme");

        interface_settings.changed["theme"].connect (() => {
            var chosen = interface_settings.get_string ("theme");
            if (chosen != theme) {
                theme = chosen;
                apply ();
            }
        });
    }

    private void apply () {
        var day = picture ("day");
        var night = picture ("night");

        // An older wallpapers package has none: better to keep the picture than to show nothing
        if (!FileUtils.test (day, EXISTS) || !FileUtils.test (night, EXISTS)) {
            debug ("No wallpapers for the %s theme in %s", theme, BACKGROUNDS_DIR);
            return;
        }

        // Before the pictures, so they are not read while the background is a plain color
        background_settings.set_string ("picture-options", "zoom");
        background_settings.set_string ("picture-uri", File.new_for_path (day).get_uri ());
        background_settings.set_string ("picture-uri-dark", File.new_for_path (night).get_uri ());
    }

    private string picture (string time) {
        return Path.build_filename (BACKGROUNDS_DIR, "oculus-%s-%s.jpg".printf (theme, time));
    }
}
