/*
 * Copyright 2025 Oculus Desktop
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Reminds the user to restart when a different graphics mode (Intel only / NVIDIA only / Hybrid) has been chosen
 * but is not running yet. The state comes from /run/oculus/gpu-mode.json, written by /usr/libexec/oculus-gpu-mode.
 */
public class SettingsDaemon.Backends.GpuMode : GLib.Object {
    internal static string STATUS_PATH = "/run/oculus/gpu-mode.json";
    private const string NOTIFICATION_ID = "graphics.mode-restart";

    private unowned GLib.Application application;
    private GLib.FileMonitor? monitor = null;
    private string notified_mode = "";

    public GpuMode (GLib.Application application) {
        this.application = application;

        var file = GLib.File.new_for_path (STATUS_PATH);
        try {
            monitor = file.monitor_file (NONE);
            monitor.changed.connect (() => check.begin ());
        } catch (Error e) {
            debug ("Cannot monitor %s: %s", STATUS_PATH, e.message);
        }

        check.begin ();
    }

    private async void check () {
        bool restart_needed = false;
        string mode = "hybrid";
        try {
            uint8[] contents;
            yield GLib.File.new_for_path (STATUS_PATH).load_contents_async (null, out contents, null);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) contents);
            var root = parser.get_root ().get_object ();
            restart_needed = root.get_boolean_member_with_default ("restart_needed", false);
            mode = root.get_string_member_with_default ("mode", "hybrid");
        } catch (Error e) {
            debug ("No graphics mode status: %s", e.message);
        }

        if (!restart_needed) {
            application.withdraw_notification (NOTIFICATION_ID);
            notified_mode = "";
            return;
        }

        // One notification per chosen mode
        if (notified_mode == mode) {
            return;
        }
        notified_mode = mode;

        string body;
        switch (mode) {
            case "intel":
                body = _("Restart to switch to Intel graphics only. NVIDIA graphics will be turned off.");
                break;
            case "nvidia":
                body = _("Restart to switch to NVIDIA graphics only.");
                break;
            default:
                body = _("Restart to switch to Hybrid graphics. Intel graphics draw the screen and NVIDIA turns on when an app needs it.");
                break;
        }

        var notification = new GLib.Notification (_("Restart to change graphics"));
        notification.set_body (body);
        notification.set_icon (new GLib.ThemedIcon ("video-display"));
        notification.set_default_action ("app.show-hardware");
        application.send_notification (NOTIFICATION_ID, notification);
    }
}
