/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Moves the game folders that launchers were allowed one at a time (before "Use For Games" in System Settings > Disks)
 * to the partitions they are on. Flagging a partition needs an administrator, so this only asks: a notification, once
 * a week, per partition. Until it is answered the old override keeps working. Once a partition is flagged (here or in
 * Disks), the user's old overrides for it are removed.
 */
public class SettingsDaemon.Backends.GameDriveMigration : GLib.Object {
    private const string HELPER = "/usr/libexec/oculus-disks-helper";
    private const int64 ASK_EVERY_SECONDS = 7 * 24 * 3600;
    internal static uint START_DELAY_SECONDS = 30;
    // Variables so that tests can describe a machine of their own
    internal static string MOUNTINFO_PATH = "/proc/self/mountinfo";
    internal static string LAUNCHERS_PATH = Utils.GameDriveMigration.LAUNCHERS_PATH;
    internal static string FLAGS_DIR = Utils.GameDriveMigration.FLAGS_DIR;
    internal static string BY_UUID_DIR = "/dev/disk/by-uuid";
    internal static string? folder_root = null;

    private unowned GLib.Application application;
    private GLib.Settings? settings = null;

    public GameDriveMigration (GLib.Application application) {
        this.application = application;

        if (SettingsSchemaSource.get_default ().lookup ("io.elementary.settings-daemon.gaming", true) != null) {
            settings = new GLib.Settings ("io.elementary.settings-daemon.gaming");
        }

        var allow = new GLib.SimpleAction ("allow-game-drive", GLib.VariantType.STRING);
        allow.activate.connect ((parameter) => allow_drive.begin (parameter.get_string ()));
        application.add_action (allow);

        // The session has just started: the mounts and the login are still settling
        Timeout.add_seconds (START_DELAY_SECONDS, () => {
            check ();
            return Source.REMOVE;
        });
    }

    private string overrides_dir () {
        return Path.build_filename (Environment.get_user_data_dir (), "flatpak", "overrides");
    }

    private GLib.GenericArray<Utils.GameDriveMigration.Drive> find () {
        string mountinfo = "";
        try {
            FileUtils.get_contents (MOUNTINFO_PATH, out mountinfo);
        } catch (FileError e) {
            return new GLib.GenericArray<Utils.GameDriveMigration.Drive> ();
        }

        string[]? roots = null;
        if (folder_root != null) {
            roots = { folder_root };
        }

        return Utils.GameDriveMigration.find (
            overrides_dir (), Utils.GameDriveMigration.launcher_ids (LAUNCHERS_PATH), mountinfo, FLAGS_DIR, BY_UUID_DIR, roots
        );
    }

    private void check () {
        var pending = new GLib.GenericArray<Utils.GameDriveMigration.Drive> ();
        var drives = find ();
        for (int i = 0; i < drives.length; i++) {
            if (drives[i].flagged) {
                Utils.GameDriveMigration.clean_up (overrides_dir (), drives[i]);
            } else {
                pending.add (drives[i]);
            }
        }

        if (pending.length == 0) {
            return;
        }

        var now = new DateTime.now_utc ().to_unix ();
        if (settings != null && now - settings.get_int64 ("game-drives-asked") < ASK_EVERY_SECONDS) {
            return;
        }

        for (int i = 0; i < pending.length; i++) {
            var drive = pending[i];
            var name = Path.get_basename (drive.mount_point);
            var notification = new GLib.Notification (_("Let game launchers use “%s”?").printf (name));
            notification.set_body (_("Your game launchers already keep games on this drive. Allowing it lets every game launcher use the whole drive, wherever it is mounted. You can change this in System Settings under Disks."));
            notification.set_icon (new GLib.ThemedIcon ("drive-harddisk"));
            notification.set_default_action_and_target_value ("app.allow-game-drive", new Variant.string (drive.uuid));
            notification.add_button_with_target_value (_("Allow"), "app.allow-game-drive", new Variant.string (drive.uuid));
            application.send_notification ("game-drive-" + drive.uuid, notification);
        }

        if (settings != null) {
            settings.set_int64 ("game-drives-asked", now);
        }
    }

    private async void allow_drive (string uuid) {
        Utils.GameDriveMigration.Drive? chosen = null;
        var drives = find ();
        for (int i = 0; i < drives.length; i++) {
            if (drives[i].uuid == uuid && !drives[i].flagged) {
                chosen = drives[i];
            }
        }

        if (chosen == null) {
            return;
        }

        try {
            var process = new Subprocess (
                SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE, "pkexec", HELPER, "games-drive", chosen.device, "on"
            );
            yield process.wait_async ();
            if (!process.get_successful ()) {
                // A password prompt that was closed, or a refusal: nothing was changed, the old folders still work
                return;
            }
        } catch (Error e) {
            warning ("Could not run the helper: %s", e.message);
            return;
        }

        Utils.GameDriveMigration.clean_up (overrides_dir (), chosen);
        application.withdraw_notification ("game-drive-" + uuid);
    }
}
