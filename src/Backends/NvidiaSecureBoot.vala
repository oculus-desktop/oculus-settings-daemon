/*
 * Copyright 2025 Oculus Desktop
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Notifies once per session when the NVIDIA kernel modules need the Oculus module-signing key to be enrolled
 * for Secure Boot (MOK). The state comes from /run/oculus/mok-status.json, written by
 * /usr/libexec/oculus-nvidia-mok at every boot and when an NVIDIA GPU appears, so this covers fresh installs,
 * upgrades from an image without NVIDIA support and a card added later.
 */
public class SettingsDaemon.Backends.NvidiaSecureBoot : GLib.Object {
    internal static string STATUS_PATH = "/run/oculus/mok-status.json";
    private const string NOTIFICATION_ID = "nvidia.secure-boot";

    private unowned GLib.Application application;
    private GLib.FileMonitor? monitor = null;
    private bool notified = false;

    public NvidiaSecureBoot (GLib.Application application) {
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
        string status = "not-needed";
        try {
            uint8[] contents;
            yield GLib.File.new_for_path (STATUS_PATH).load_contents_async (null, out contents, null);
            var parser = new Json.Parser ();
            parser.load_from_data ((string) contents);
            status = parser.get_root ().get_object ().get_string_member_with_default ("status", "not-needed");
        } catch (Error e) {
            debug ("No NVIDIA Secure Boot status: %s", e.message);
        }

        if (status != "needs-enrollment") {
            application.withdraw_notification (NOTIFICATION_ID);
            notified = false;
            return;
        }

        if (notified) {
            return;
        }
        notified = true;

        var notification = new GLib.Notification (_("NVIDIA graphics need approval"));
        notification.set_body (_("Secure Boot needs a one-time approval before this computer can use its NVIDIA graphics."));
        notification.set_icon (new GLib.ThemedIcon ("video-display"));
        notification.set_priority (HIGH);
        notification.set_default_action ("app.show-hardware");
        application.send_notification (NOTIFICATION_ID, notification);
    }
}
