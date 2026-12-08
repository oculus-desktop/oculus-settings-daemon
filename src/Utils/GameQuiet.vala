/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Do Not Disturb while a game runs: turn it on when play starts, and afterwards turn it off again only if it was us who
 * turned it on and the user has not touched it since. `silenced_by_us` is kept by the caller across restarts, so a
 * daemon that dies during a game cannot leave Do Not Disturb stuck on.
 */
public class SettingsDaemon.Utils.GameQuiet : GLib.Object {
    public bool enabled { get; set; default = true; }
    public bool playing { get; set; default = false; }
    public bool do_not_disturb { get; set; default = false; }
    public bool silenced_by_us { get; set; default = false; }

    private bool active = false;

    /** Call after changing `enabled` or `playing`; changes do_not_disturb and silenced_by_us as needed. */
    public void update () {
        var now = enabled && playing;
        if (now && !active) {
            // Already silent means the user chose that (or we did, before a restart): nothing to take over
            if (!do_not_disturb) {
                silenced_by_us = true;
                do_not_disturb = true;
            }
        } else if (!now && silenced_by_us) {
            silenced_by_us = false;
            do_not_disturb = false;
        }

        // Only the start of play silences: more GameMode clients joining must not undo the user's choice
        active = now;
    }

    /** The user changed Do Not Disturb: it is theirs now, until the next game. */
    public void user_changed (bool value) {
        if (value == do_not_disturb) {
            return;
        }

        do_not_disturb = value;
        silenced_by_us = false;
    }
}
