/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Tokyo brings Omarchy's default fonts: choosing it sets them, and choosing another theme after it puts the desktop's
 * own back. Between the other themes, and when a session starts, the fonts are left as they are.
 */
public class SettingsDaemon.Backends.ThemeFonts : Object {
    // Omarchy's apps get GNOME's interface font, its pages Liberation, its bar and terminals JetBrains Mono
    private const string[,] TOKYO = {
        { "font-name", "Adwaita Sans 9" },
        { "document-font-name", "Liberation Sans 10" },
        { "monospace-font-name", "JetBrains Mono 10" }
    };

    private Settings interface_settings;
    private Settings gnome_interface_settings;
    private string theme;

    construct {
        interface_settings = new Settings ("io.elementary.settings-daemon.interface");
        gnome_interface_settings = new Settings ("org.gnome.desktop.interface");
        theme = interface_settings.get_string ("theme");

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
}
