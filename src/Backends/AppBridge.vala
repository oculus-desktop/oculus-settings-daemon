/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Lets an allowlisted sandboxed app (Lutris) start games and launchers that are installed as Flatpaks, without
 * `--talk-name=org.freedesktop.Flatpak`. Its own bus name, so it is not a host app's name. The caller is found
 * out from its sandbox (like xdg-desktop-portal does), never taken from an argument, and there is no way to pass
 * a Flatpak option: see Utils/AppBridgePolicy.vala and docs/adr/0016-sandbox-bridges.md.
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
    /** Set by the application: the dialog that offers game protection */
    public GameProtection? game_protection_offer = null;
    private GLib.HashTable<string, int> running = new GLib.HashTable<string, int> (str_hash, str_equal);

    public AppBridge (DBusConnection connection, string? policy_path = null) {
        this.connection = connection;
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


    


    

    /**
     * Asks the user, on the host, whether to turn on the kernel settings that Easy Anti-Cheat games need. Only the game
     * launchers listed in game-launchers.conf may ask, and they can't say what to do: the answer is the user's.
     *
     * @return on, started, later or never
     */
    public async string game_protection (BusName sender) throws DBusError, IOError {
        var app_id = yield caller_identity (sender);
        if (!(app_id in Utils.GameDriveMigration.launcher_ids (GameDriveMigration.LAUNCHERS_PATH)) || game_protection_offer == null) {
            throw new DBusError.ACCESS_DENIED ("%s may not ask about game protection", app_id);
        }

        return yield game_protection_offer.offer ();
    }

    /**
     * Has the app services run the caller's own action marked OnLaunch= (once per person, such as being let in to a service the
     * app installed for the whole computer). Only the game launchers in game-launchers.conf may ask, and only for their own
     * app: the actions are the ones the administrator approved with the app.
     *
     * @return 0 when it succeeded, else its exit status
     */
    public async int run_launch_action (string action, BusName sender) throws DBusError, IOError {
        var app_id = yield caller_identity (sender);
        if (!(app_id in Utils.GameDriveMigration.launcher_ids (GameDriveMigration.LAUNCHERS_PATH)) || !Regex.match_simple ("^[a-z][a-z0-9-]{0,31}$", action)) {
            throw new DBusError.ACCESS_DENIED ("%s may not run %s", app_id, action);
        }

        var reply = yield connection_system ().call (
            "com.oculusdesktop.AppServices", "/com/oculusdesktop/AppServices", "com.oculusdesktop.AppServices",
            "RunLaunchAction", new Variant ("(ss)", app_id, action), new VariantType ("(is)"), DBusCallFlags.NONE, 60000
        );
        int status;
        string output;
        reply.get ("(is)", out status, out output);
        if (status != 0) {
            warning ("%s %s: %s", app_id, action, output.strip ());
        }
        return status;
    }

    private DBusConnection connection_system () throws IOError {
        return Bus.get_sync (BusType.SYSTEM);
    }
}
