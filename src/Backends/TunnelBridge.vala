/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Opens AWS Systems Manager (SSM) port-forwarding tunnels for an allowlisted sandboxed app (Sequeler), using the AWS profiles
 * of the user's host account. The app never sees `~/.aws` or the `aws` command: it names a profile, an instance and a database
 * address, and gets a port on 127.0.0.1 back. Its own bus name, so it is not a host app's name. The caller is found out from its
 * sandbox (like xdg-desktop-portal does), never taken from an argument, every value is checked, and the AWS CLI is started
 * without a shell: see Utils/TunnelPolicy.vala and docs/adr/0017-tunnel-bridge.md.
 */
public struct SettingsDaemon.Backends.TunnelInfo {
    public uint handle;
    public uint port;
}

[DBus (name = "com.oculusdesktop.TunnelBridge")]
public class SettingsDaemon.Backends.TunnelBridge : GLib.Object {
    public const string BUS_NAME = "com.oculusdesktop.TunnelBridge";
    public const string OBJECT_PATH = "/com/oculusdesktop/TunnelBridge";
    // `aws ssm start-session` starts the Session Manager plugin, which prints "Waiting for connections" once the port is open
    private const string READY_LINE = "Waiting for connections";
    private const uint READY_TIMEOUT_SECONDS = 45;
    private const uint KILL_AFTER_SECONDS = 5;

    private class Tunnel {
        public Subprocess process;
        public string app_id;
        public string sender;
        public bool closing = false;
        public bool finished = false;
    }

    private DBusConnection connection;
    private Utils.TunnelPolicy.Policy policy;
    private string aws_command;
    private uint registration_id = 0;
    private uint name_id = 0;
    private uint next_handle = 1;
    private GLib.HashTable<uint, Tunnel> tunnels = new GLib.HashTable<uint, Tunnel> (direct_hash, direct_equal);
    private GLib.HashTable<string, uint> watches = new GLib.HashTable<string, uint> (str_hash, str_equal);

    public TunnelBridge (DBusConnection connection, string? policy_path = null, string? aws_command = null) {
        this.connection = connection;
        policy = Utils.TunnelPolicy.Policy.load (
            policy_path ?? Environment.get_variable ("OCULUS_TUNNEL_BRIDGE_POLICY") ?? Utils.TunnelPolicy.DEFAULT_POLICY_PATH
        );
        this.aws_command = aws_command ?? Environment.get_variable ("OCULUS_TUNNEL_BRIDGE_AWS") ?? "aws";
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

        foreach (unowned var tunnel in tunnels.get_values ()) {
            end (tunnel);
        }
    }

    private async string caller (string sender) throws DBusError {
        var app_id = yield Utils.CallerInfo.app_id (connection, sender);
        if (app_id == null) {
            throw new DBusError.ACCESS_DENIED ("Only Flatpak apps can use the tunnel bridge");
        }

        if (!policy.caller_allowed (app_id)) {
            throw new DBusError.ACCESS_DENIED ("%s is not allowed to use the tunnel bridge", app_id);
        }

        return app_id;
    }

    /** The names of the AWS profiles in the user's `~/.aws/config` and `~/.aws/credentials`. Names only. */
    public async string[] list_aws_profiles (BusName sender) throws DBusError, IOError {
        yield caller (sender);
        return Utils.TunnelPolicy.list_aws_profiles ();
    }

    /**
     * Opens `aws ssm start-session` with the port-forwarding document and returns when the port is open.
     *
     * @param profile a profile from list_aws_profiles
     * @param region an AWS region, or "" for the profile's own
     * @param target the instance ID ("i-..." or "mi-...") that reaches the database
     * @param remote_host the database's address as that instance sees it
     * @param remote_port the database's port
     * @return a handle (for close and the Closed signal) and the port to connect to on 127.0.0.1
     */
    public async TunnelInfo open_ssm_tunnel (
        string profile, string region, string target, string remote_host, uint remote_port, BusName sender
    ) throws DBusError, IOError {
        var app_id = yield caller (sender);

        var problem = Utils.TunnelPolicy.check_ssm_request (profile, region, target, remote_host, remote_port);
        if (problem != null) {
            throw new DBusError.INVALID_ARGS (problem);
        }

        if (!(profile in Utils.TunnelPolicy.list_aws_profiles ())) {
            throw new DBusError.INVALID_ARGS ("There is no AWS profile named %s", profile);
        }

        if (count_for (app_id) >= Utils.TunnelPolicy.MAX_TUNNELS_PER_APP) {
            throw new DBusError.LIMITS_EXCEEDED ("Too many tunnels are open");
        }

        uint local_port;
        Subprocess process;
        try {
            local_port = Utils.TunnelPolicy.free_loopback_port ();
            var launcher = new SubprocessLauncher (SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_MERGE);
            // No pager, no prompts: nobody is at this process's terminal
            launcher.setenv ("AWS_PAGER", "", true);
            process = launcher.spawnv (Utils.TunnelPolicy.build_ssm_command (
                aws_command, profile, region, target, remote_host, remote_port, local_port
            ));
        } catch (Error e) {
            throw new DBusError.FAILED ("Could not start the AWS CLI: %s", e.message);
        }

        var handle = next_handle++;
        var tunnel = new Tunnel () { process = process, app_id = app_id, sender = (string) sender };
        tunnels[handle] = tunnel;
        watch_caller ((string) sender);

        var output = new DataInputStream (process.get_stdout_pipe ());
        string[] lines = {};
        bool ready = false;
        var cancellable = new Cancellable ();
        var timeout = Timeout.add_seconds (READY_TIMEOUT_SECONDS, () => {
            cancellable.cancel ();
            return Source.REMOVE;
        });

        try {
            string? line;
            while ((line = yield output.read_line_async (Priority.DEFAULT, cancellable)) != null) {
                lines += line;
                if (READY_LINE in line) {
                    ready = true;
                    break;
                }
            }
        } catch (Error e) {
            // Timed out, or the pipe broke: not ready
            debug ("Waiting for the tunnel %u: %s", handle, e.message);
        }

        Source.remove (timeout);

        if (!ready) {
            var detail = Utils.TunnelPolicy.summarize_output (lines);
            end (tunnel);
            yield finish (handle, tunnel, null);
            throw new DBusError.FAILED (
                "%s", detail != "" ? detail : (cancellable.is_cancelled () ? "The tunnel did not open in time" : "The AWS CLI stopped")
            );
        }

        // Drain the output so the CLI never blocks on a full pipe, and report when it ends
        run_tunnel.begin (handle, tunnel, output);
        return TunnelInfo () { handle = handle, port = local_port };
    }

    /** Ends a tunnel the caller opened. */
    public async void close (uint handle, BusName sender) throws DBusError, IOError {
        var app_id = yield caller (sender);

        var tunnel = tunnels[handle];
        if (tunnel == null || tunnel.app_id != app_id || tunnel.sender != (string) sender) {
            throw new DBusError.INVALID_ARGS ("There is no such tunnel");
        }

        end (tunnel);
    }

    // Declared for the interface; finish () sends it to the caller alone
    public signal void closed (uint handle, string reason);

    private int count_for (string app_id) {
        int count = 0;
        foreach (unowned var tunnel in tunnels.get_values ()) {
            if (tunnel.app_id == app_id) {
                count++;
            }
        }

        return count;
    }

    private async void run_tunnel (uint handle, Tunnel tunnel, DataInputStream output) {
        try {
            while ((yield output.read_line_async (Priority.LOW, null)) != null) {
                // Not kept: the session's own chatter
            }
        } catch (Error e) {
            debug ("Tunnel %u output: %s", handle, e.message);
        }

        yield finish (handle, tunnel, tunnel.closing ? "closed" : "ended");
    }

    private async void finish (uint handle, Tunnel tunnel, string? reason) {
        try {
            yield tunnel.process.wait_async ();
        } catch (Error e) {
            warning ("Lost track of a tunnel of %s: %s", tunnel.app_id, e.message);
        }

        tunnel.finished = true;
        tunnels.remove (handle);
        unwatch_if_idle (tunnel.sender);

        if (reason != null) {
            try {
                // To the caller only
                connection.emit_signal (
                    tunnel.sender, OBJECT_PATH, BUS_NAME, "Closed", new Variant ("(us)", handle, reason)
                );
            } catch (Error e) {
                debug ("Could not report the end of a tunnel to %s: %s", tunnel.sender, e.message);
            }
        }
    }

    /** Ends the AWS CLI and the plugin it started: they share the process group `setsid` made, and nothing else is in it. */
    private void end (Tunnel tunnel) {
        if (tunnel.finished) {
            return;
        }

        tunnel.closing = true;
        signal_group (tunnel, Posix.Signal.TERM);
        Timeout.add_seconds (KILL_AFTER_SECONDS, () => {
            if (!tunnel.finished) {
                signal_group (tunnel, Posix.Signal.KILL);
            }

            return Source.REMOVE;
        });
    }

    private void signal_group (Tunnel tunnel, int signal_number) {
        var identifier = tunnel.process.get_identifier ();
        if (identifier == null) {
            return;
        }

        var pid = (Posix.pid_t) int.parse (identifier);
        if (pid > 1) {
            Posix.kill (-pid, signal_number);
        }
    }

    // A caller that leaves the bus (or crashes) takes its tunnels with it
    private void watch_caller (string sender) {
        if (sender in watches) {
            return;
        }

        watches[sender] = Bus.watch_name_on_connection (connection, sender, BusNameWatcherFlags.NONE, null, (c, name) => {
            foreach (unowned var tunnel in tunnels.get_values ()) {
                if (tunnel.sender == name) {
                    end (tunnel);
                }
            }
        });
    }

    private void unwatch_if_idle (string sender) {
        foreach (unowned var tunnel in tunnels.get_values ()) {
            if (tunnel.sender == sender) {
                return;
            }
        }

        var id = watches[sender];
        if (id != 0) {
            watches.remove (sender);
            Idle.add (() => {
                Bus.unwatch_name (id);
                return Source.REMOVE;
            });
        }
    }
}
