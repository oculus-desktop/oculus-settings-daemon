/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * The offer that a game launcher triggers (app bridge, GameProtection) when Easy Anti-Cheat's kernel settings are off.
 * A sandboxed launcher can't draw a dialog on the host, so the daemon does. Turning the settings on needs an
 * administrator and a restart; the launcher itself starts either way.
 */
public class SettingsDaemon.Backends.GameProtection : GLib.Object {
    private const string HELPER = "/usr/libexec/oculus-game-protection";

    // Set by tests, which can't join groups
    internal static bool? assume_administrator = null;

    private GLib.Settings? settings = null;
    private bool asking = false;

    public GameProtection () {
        if (SettingsSchemaSource.get_default ().lookup ("io.elementary.settings-daemon.gaming", true) != null) {
            settings = new GLib.Settings ("io.elementary.settings-daemon.gaming");
        }
    }

    private async string run_helper (string argument) throws Error {
        var process = new Subprocess (SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_PIPE,
                                      "pkexec", HELPER, argument);
        string? output;
        string? errors;
        yield process.communicate_utf8_async (null, null, out output, out errors);
        if (!process.get_successful ()) {
            throw new IOError.FAILED ((errors ?? "").strip ());
        }

        return output ?? "";
    }

    private static string state_of (string json) throws Error {
        var parser = new Json.Parser ();
        parser.load_from_data (json);
        return parser.get_root ().get_object ().get_string_member ("state");
    }

    /* Whether this account may be asked for an administrator password: a member of wheel */
    private static bool administrator () {
        if (assume_administrator != null) {
            return assume_administrator;
        }

        unowned Posix.Group? group = Posix.getgrnam ("wheel");
        if (group == null) {
            return false;
        }

        var user = Environment.get_user_name ();
        foreach (unowned var member in group.gr_mem) {
            if (member == user) {
                return true;
            }
        }

        return false;
    }

    private void restart () {
        try {
            var bus = Bus.get_sync (BusType.SYSTEM);
            bus.call_sync ("org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
                           "Reboot", new Variant ("(b)", true), null, DBusCallFlags.NONE, -1);
        } catch (Error e) {
            warning ("Could not restart: %s", e.message);
        }
    }

    /**
     * @return on, started, later or never
     */
    public async string offer () {
        if (asking) {
            return "later";
        }

        string state;
        try {
            state = state_of (yield run_helper ("status"));
        } catch (Error e) {
            // Nothing to offer on a computer that can't tell (an older image without the helper)
            debug ("Game protection status: %s", e.message);
            return "later";
        }

        var never = settings != null && settings.get_boolean ("game-protection-never");
        var step = Utils.GameProtection.next_step (state, never, administrator ());
        if (step == Utils.GameProtection.Step.NOTHING || step == Utils.GameProtection.Step.NEVER) {
            return Utils.GameProtection.answer (step, false);
        }

        if (step == Utils.GameProtection.Step.SETTINGS) {
            try {
                yield AppInfo.launch_default_for_uri_async ("settings://security/game-protection", null);
            } catch (Error e) {
                debug ("Could not open Settings: %s", e.message);
            }

            return Utils.GameProtection.answer (step, false);
        }

        asking = true;
        var restart_only = step == Utils.GameProtection.Step.RESTART;
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (
            restart_only ? _("Restart to turn on game protection?") : _("Turn on game protection to play Fortnite?"),
            restart_only
                ? _("Game protection is set up and takes effect after a restart.")
                : _("Games that use Easy Anti-Cheat need kernel settings that stop other programs from changing the system while they run. This computer restarts to apply them. Until you turn it off in Settings, it can't hibernate and won't load drivers that are not signed."),
            "preferences-system-privacy",
            Gtk.ButtonsType.NONE
        ) {
            modal = true
        };
        var dont_ask = new Gtk.CheckButton.with_label (_("Don't ask again"));
        if (!restart_only) {
            dialog.custom_bin.append (dont_ask);
        }

        dialog.add_button (_("Not Now"), Gtk.ResponseType.CANCEL);
        var accept = dialog.add_button (restart_only ? _("Restart Now") : _("Turn On and Restart"),
                                        Gtk.ResponseType.ACCEPT);
        accept.add_css_class (Granite.CssClass.SUGGESTED);

        var response = Gtk.ResponseType.CANCEL;
        dialog.response.connect ((id) => {
            response = (Gtk.ResponseType) id;
            offer.callback ();
        });
        dialog.present ();
        yield;
        dialog.destroy ();
        asking = false;

        if (response != Gtk.ResponseType.ACCEPT) {
            if (dont_ask.active && settings != null) {
                settings.set_boolean ("game-protection-never", true);
                return "never";
            }

            return "later";
        }

        if (!restart_only) {
            try {
                yield run_helper ("on");
            } catch (Error e) {
                // A closed password prompt or a refusal: the launcher starts as usual
                warning ("Could not turn on game protection: %s", e.message);
                return "later";
            }
        }

        restart ();
        return "started";
    }
}
