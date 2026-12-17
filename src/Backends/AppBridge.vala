/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Lets an allowlisted sandboxed app (Lutris) start games and launchers that are installed as Flatpaks, without
 * `--talk-name=org.freedesktop.Flatpak`. Its own bus name, so it is not a host app's name. The caller is found
 * out from its sandbox (like xdg-desktop-portal does), never taken from an argument, and there is no way to pass
 * a Flatpak option: see Utils/AppBridgePolicy.vala and docs/adr/0016-sandbox-bridges.md.
 *
 * Two more things for the game launchers in the policy's [GamesFolders]: AddGamesFolder, which makes a folder on a drive
 * writable for the caller after the user picks it in a dialog the daemon shows, and RestartApp, which starts the caller
 * again once it has quit (the new folder is a mount that only a new sandbox has).
 */
public struct SettingsDaemon.Backends.SteamAccount {
    public string id;
    public string persona;
}

[DBus (name = "com.oculusdesktop.AppBridge")]
public class SettingsDaemon.Backends.AppBridge : GLib.Object {
    public const string BUS_NAME = "com.oculusdesktop.AppBridge";
    public const string OBJECT_PATH = "/com/oculusdesktop/AppBridge";

    private DBusConnection connection;
    private Utils.AppBridgePolicy.Policy policy;
    private uint registration_id = 0;
    private uint name_id = 0;
    private uint next_handle = 1;
    private GLib.HashTable<string, int> running = new GLib.HashTable<string, int> (str_hash, str_equal);
    // Apps with a folder dialog open or a restart pending: one each
    private GLib.HashTable<string, bool> asking = new GLib.HashTable<string, bool> (str_hash, str_equal);
    private GLib.HashTable<string, bool> restarting = new GLib.HashTable<string, bool> (str_hash, str_equal);
    private string? overrides_data_dir;
    private string[] games_folder_roots = Utils.AppBridgePolicy.GAMES_FOLDER_ROOTS;
    // How long the caller has to quit after RestartApp
    private const uint RESTART_WAIT_SECONDS = 30;

    public AppBridge (DBusConnection connection, string? policy_path = null) {
        this.connection = connection;
        // Only the end-to-end test sets this: a colon-separated list standing in for /var/mnt, /run/media and /media
        unowned var roots = Environment.get_variable ("OCULUS_GAMES_FOLDER_ROOTS");
        if (roots != null && roots != "") {
            games_folder_roots = roots.split (":");
        }

        policy = Utils.AppBridgePolicy.Policy.load (
            policy_path ?? Environment.get_variable ("OCULUS_APP_BRIDGE_POLICY") ?? Utils.AppBridgePolicy.DEFAULT_POLICY_PATH
        );
    }

    public void register (bool own_name = true) throws Error {
        registration_id = connection.register_object (OBJECT_PATH, this);
        if (own_name) {
            name_id = Bus.own_name_on_connection (connection, BUS_NAME, BusNameOwnerFlags.NONE, null, null);
        }
    }

    public void unregister () {
        if (name_id != 0) {
            Bus.unown_name (name_id);
            name_id = 0;
        }

        if (registration_id != 0) {
            connection.unregister_object (registration_id);
            registration_id = 0;
        }
    }

    private async string caller_identity (string sender) throws DBusError {
        var app_id = yield Utils.CallerInfo.app_id (connection, sender);
        if (app_id == null) {
            throw new DBusError.ACCESS_DENIED ("Only Flatpak apps can use the app bridge");
        }

        return app_id;
    }

    private async string caller (string sender) throws DBusError {
        var app_id = yield caller_identity (sender);
        if (!policy.caller_allowed (app_id)) {
            throw new DBusError.ACCESS_DENIED ("%s is not allowed to use the app bridge", app_id);
        }

        return app_id;
    }

    /** The apps the caller may start: installed Flatpaks that are games or listed launchers. */
    public async Utils.AppBridgePolicy.AppEntry[] list_apps (BusName sender) throws DBusError, IOError {
        yield caller (sender);
        return Utils.AppBridgePolicy.list_apps (policy);
    }

    /**
     * Starts the app with `flatpak run`, in its own sandbox.
     *
     * @param selection only "arch", "branch" and "installation" (strings); any other key is refused
     * @return a handle for the Exited signal
     */
    public async uint run (
        string app_id, HashTable<string, Variant> selection, string[] args, BusName sender
    ) throws DBusError, IOError {
        var caller_id = yield caller (sender);

        if (!Utils.AppBridgePolicy.valid_app_id (app_id) || app_id.has_prefix ("-")) {
            throw new DBusError.INVALID_ARGS ("Invalid app ID");
        }

        string arch = "", branch = "", installation = "";
        var iter = HashTableIter<string, Variant> (selection);
        string key;
        Variant value;
        while (iter.next (out key, out value)) {
            if (!value.is_of_type (VariantType.STRING)) {
                throw new DBusError.INVALID_ARGS ("%s must be a string", key);
            }

            switch (key) {
                case "arch":
                    arch = value.get_string ();
                    break;
                case "branch":
                    branch = value.get_string ();
                    break;
                case "installation":
                    installation = value.get_string ();
                    break;
                default:
                    // --command, --filesystem, --env and the rest of Flatpak's options end up here
                    throw new DBusError.INVALID_ARGS ("Not allowed: %s", key);
            }
        }

        var problem = Utils.AppBridgePolicy.check_selection (arch, branch, installation);
        if (problem == null) {
            problem = Utils.AppBridgePolicy.check_args (args);
        }

        if (problem != null) {
            throw new DBusError.INVALID_ARGS (problem);
        }

        if (!Utils.AppBridgePolicy.launchable (policy, app_id)) {
            throw new DBusError.ACCESS_DENIED ("%s cannot be started from here", app_id);
        }

        var count = running[caller_id];
        if (count >= Utils.AppBridgePolicy.MAX_RUNNING_PER_APP) {
            throw new DBusError.LIMITS_EXCEEDED ("Too many apps are running");
        }

        Subprocess process;
        try {
            // No shell, no environment or working directory from the caller
            var launcher = new SubprocessLauncher (SubprocessFlags.STDIN_INHERIT);
            // What Lutris starts here is a game or a game launcher, as if from its own menu entry
            Utils.GpuLaunch.apply (launcher, app_id);
            process = launcher.spawnv (Utils.AppBridgePolicy.build_command (app_id, arch, branch, installation, args));
        } catch (Error e) {
            throw new DBusError.FAILED ("Could not start %s: %s", app_id, e.message);
        }

        var handle = next_handle++;
        running[caller_id] = count + 1;
        watch.begin (process, handle, caller_id, (string) sender);
        return handle;
    }

    private async void watch (Subprocess process, uint handle, string caller_id, string sender) {
        int status = 1;
        try {
            yield process.wait_async ();
            status = process.get_if_exited () ? process.get_exit_status () : 128 + process.get_term_sig ();
        } catch (Error e) {
            warning ("Lost track of %s: %s", caller_id, e.message);
        }

        var count = running[caller_id];
        if (count <= 1) {
            running.remove (caller_id);
        } else {
            running[caller_id] = count - 1;
        }

        try {
            // To the caller only
            connection.emit_signal (
                sender, OBJECT_PATH, BUS_NAME, "Exited", new Variant ("(ui)", handle, status)
            );
        } catch (Error e) {
            debug ("Could not report the exit to %s: %s", sender, e.message);
        }
    }

    // Declared for the interface; watch () sends it to the caller alone
    public signal void exited (uint handle, int status);

    /** The Steam account used last (SteamID64 and name): public identifiers only. */
    public async SteamAccount steam_account (BusName sender) throws DBusError, IOError {
        yield caller (sender);

        string steam_id, persona;
        if (!Utils.AppBridgePolicy.steam_account (Environment.get_home_dir (), out steam_id, out persona)) {
            throw new DBusError.FAILED ("There is no Steam account");
        }

        return SteamAccount () { id = steam_id, persona = persona };
    }

    /** Opens Software on the app, so the user decides about the installation. */
    public async void install (string app_id, BusName sender) throws DBusError, IOError {
        yield caller (sender);

        if (!Utils.AppBridgePolicy.valid_app_id (app_id)) {
            throw new DBusError.INVALID_ARGS ("Invalid app ID");
        }

        try {
            yield AppInfo.launch_default_for_uri_async ("appstream://" + app_id, null);
        } catch (Error e) {
            throw new DBusError.FAILED ("Could not open Software: %s", e.message);
        }
    }

    private async string games_folder_caller (string sender) throws DBusError {
        // Its own list: Nexus Launcher may ask for a folder without being allowed to start other apps
        var app_id = yield caller_identity (sender);
        if (!policy.games_folder_allowed (app_id)) {
            throw new DBusError.ACCESS_DENIED ("%s cannot ask for games folders", app_id);
        }

        return app_id;
    }

    /**
     * Asks the user for a folder on a drive and lets the caller write to it, from its next start. The caller names no
     * path: the user picks it in a dialog shown here, which is what allows it. Adds `filesystems=<folder>` to the
     * caller's own Flatpak overrides, so Settings > Applications and `flatpak override --user --nofilesystem=` can take it back.
     *
     * @return the folder, or "" when the user cancelled
     */
    public async string add_games_folder (BusName sender) throws DBusError, IOError {
        var app_id = yield games_folder_caller (sender);

        if (asking.contains (app_id)) {
            throw new DBusError.LIMITS_EXCEEDED ("A folder is already being chosen");
        }

        asking[app_id] = true;
        try {
            var title = "Choose a folder for games from %s".printf (Utils.AppBridgePolicy.app_name (app_id));
            string? chosen = yield Utils.FolderChooser.choose (connection, title);
            if (chosen == null) {
                return "";
            }

            string resolved;
            var problem = Utils.AppBridgePolicy.check_games_folder (chosen, games_folder_roots, out resolved);
            if (problem != null) {
                throw new DBusError.INVALID_ARGS (problem);
            }

            Utils.AppBridgePolicy.grant_folder (
                Utils.AppBridgePolicy.overrides_path (app_id, overrides_data_dir), resolved
            );
            return resolved;
        } catch (DBusError e) {
            throw e;
        } catch (Error e) {
            throw new DBusError.FAILED ("Could not allow the folder: %s", e.message);
        } finally {
            asking.remove (app_id);
        }
    }

    /**
     * Starts the caller's own app again, with plain arguments of its own (a game or install URL, never an option),
     * once the caller's connection has gone. The caller quits right after this returns. Only the caller itself.
     */
    public async void restart_app (string[] args, BusName sender) throws DBusError, IOError {
        var app_id = yield games_folder_caller (sender);

        var problem = Utils.AppBridgePolicy.check_restart_args (args);
        if (problem != null) {
            throw new DBusError.INVALID_ARGS (problem);
        }

        if (restarting.contains (app_id)) {
            throw new DBusError.LIMITS_EXCEEDED ("%s is already restarting", app_id);
        }

        restarting[app_id] = true;
        // The caller's array is freed when this method returns, and the restart happens later
        string[] words = {};
        foreach (unowned var arg in args) {
            words += arg.dup ();
        }

        restart_when_gone.begin (app_id, (string) sender, (owned) words);
    }

    private async void restart_when_gone (string app_id, string sender, owned string[] args) {
        bool gone = false;
        bool left = false;
        bool timed_out = false;
        bool waiting = false;
        // Whichever comes first, the caller leaving or the time running out, ends the wait once. It is only woken
        // while this function is actually waiting, never during another yield.
        SourceFunc stop_waiting = () => {
            if (!gone) {
                gone = true;
                if (waiting) {
                    Idle.add (() => {
                        restart_when_gone.callback ();
                        return Source.REMOVE;
                    });
                }
            }

            return Source.REMOVE;
        };

        var subscription = connection.signal_subscribe (
            "org.freedesktop.DBus", "org.freedesktop.DBus", "NameOwnerChanged", "/org/freedesktop/DBus", sender,
            DBusSignalFlags.NONE,
            (conn, sender_name, object_path, interface_name, signal_name, parameters) => {
                string name, old_owner, new_owner;
                parameters.get ("(sss)", out name, out old_owner, out new_owner);
                if (new_owner == "") {
                    left = true;
                    stop_waiting ();
                }
            }
        );
        var timeout = Timeout.add_seconds (RESTART_WAIT_SECONDS, () => {
            timed_out = true;
            return stop_waiting ();
        });

        // The caller may have gone already
        try {
            yield connection.call (
                "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetNameOwner",
                new Variant ("(s)", sender), null, DBusCallFlags.NONE, -1
            );
        } catch (Error e) {
            left = true;
            gone = true;
        }

        if (!gone) {
            waiting = true;
            yield;
        }

        if (!timed_out) {
            Source.remove (timeout);
        }
        connection.signal_unsubscribe (subscription);

        if (!left) {
            // The caller did not quit: starting it again would only wake it
            warning ("%s did not quit after asking to restart; not starting it again", app_id);
            restarting.remove (app_id);
            return;
        }

        // Let the old sandbox finish going away, so the new one starts the app and does not just wake the old one
        Timeout.add (500, restart_when_gone.callback);
        yield;

        try {
            var launcher = new SubprocessLauncher (SubprocessFlags.STDIN_INHERIT);
            Utils.GpuLaunch.apply (launcher, app_id);
            launcher.spawnv (Utils.AppBridgePolicy.build_command (app_id, "", "", "", args));
        } catch (Error e) {
            warning ("Could not restart %s: %s", app_id, e.message);
        }

        restarting.remove (app_id);
    }
}
