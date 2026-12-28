/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Tokyo draws all its text in one monospace font: choosing it sets the desktop's fonts to it, and choosing another theme
 * after it puts the desktop's own back. Between the other themes the fonts are left as they are.
 */
public class SettingsDaemon.Backends.ThemeFonts : Object {
    // Sizes are the ones the desktop had; only the family is Tokyo's
    private const string[,] TOKYO = {
        { "font-name", "JetBrains Mono 9" },
        { "document-font-name", "JetBrains Mono 10" },
        { "monospace-font-name", "JetBrains Mono 10" }
    };

    // What an earlier Tokyo set, so that someone already on it moves to the fonts above
    private const string[,] EARLIER_TOKYO = {
        { "font-name", "Adwaita Sans 9" },
        { "document-font-name", "Liberation Sans 10" }
    };

    private Settings interface_settings;
    private Settings gnome_interface_settings;
    private string theme;

    construct {
        interface_settings = new Settings ("io.elementary.settings-daemon.interface");
        gnome_interface_settings = new Settings ("org.gnome.desktop.interface");
        theme = interface_settings.get_string ("theme");

        if (theme == "tokyo") {
            update_earlier_tokyo ();
        }

        interface_settings.changed["theme"].connect (() => {
            var chosen = interface_settings.get_string ("theme");
            if (chosen == theme) {
                return;
            }

            var left = theme;
            theme = chosen;
            for (var i = 0; i < TOKYO.length[0]; i++) {
                if (chosen == "tokyo") {
                    gnome_interface_settings.set_string (TOKYO[i, 0], TOKYO[i, 1]);
                } else if (left == "tokyo") {
                    gnome_interface_settings.reset (TOKYO[i, 0]);
                }
            }
        });
    }

    // A font the person picked themselves is not one of the earlier ones, and stays
    private void update_earlier_tokyo () {
        for (var i = 0; i < EARLIER_TOKYO.length[0]; i++) {
            var key = EARLIER_TOKYO[i, 0];
            if (gnome_interface_settings.get_string (key) == EARLIER_TOKYO[i, 1]) {
                // Both tables list these keys in the same order
                gnome_interface_settings.set_string (key, TOKYO[i, 1]);
            }
        }
    }
}
