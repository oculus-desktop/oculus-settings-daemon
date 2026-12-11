/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * What the tunnel bridge (Backends/TunnelBridge.vala) lets a sandboxed app ask for. No D-Bus in here, so the rules can be
 * tested. Every value a caller sends is checked here before it becomes part of a command line, and the command is built as an
 * argument vector (no shell). See docs/adr/0017-tunnel-bridge.md.
 */
namespace SettingsDaemon.Utils.TunnelPolicy {
    public const string DEFAULT_POLICY_PATH = "/usr/share/oculus/tunnel-bridge.conf";
    public const int MAX_TUNNELS_PER_APP = 8;
    public const string SSM_DOCUMENT = "AWS-StartPortForwardingSessionToRemoteHost";
    private const int64 MAX_CONFIG_BYTES = 1048576;

    /** Who may ask. */
    public class Policy : GLib.Object {
        private string[] callers = {};

        public static Policy load (string path) {
            var policy = new Policy ();
            var key_file = new KeyFile ();
            try {
                key_file.load_from_file (path, KeyFileFlags.NONE);
                policy.callers = key_file.get_string_list ("Callers", "Apps");
            } catch (Error e) {
                // No policy means nobody is allowed
                message ("No tunnel bridge policy at %s: %s", path, e.message);
            }

            return policy;
        }

        public bool caller_allowed (string? app_id) {
            return app_id != null && app_id in callers;
        }
    }

    /** AWS profile names as `aws --profile` takes them. Anything outside this set is not offered, whatever the file says. */
    public bool valid_profile_name (string name) {
        if (name == "" || name.length > 128 || name[0] == '-' || name[0] == '.') {
            return false;
        }

        for (int i = 0; i < name.length; i++) {
            char c = name[i];
            if (!(c.isalnum () || c == '_' || c == '-' || c == '.' || c == '@' || c == '+')) {
                return false;
            }
        }

        return true;
    }

    /** "us-east-1", "us-gov-west-1", "cn-north-1"; empty means the profile's own region. */
    public bool valid_region (string region) {
        if (region == "") {
            return true;
        }

        try {
            return new Regex ("\\A[a-z]{2}(-[a-z]+)+-[0-9]{1,2}\\z").match (region);
        } catch (RegexError e) {
            return false;
        }
    }

    /** An EC2 instance ("i-0123...") or a managed (hybrid) instance ("mi-0123..."). */
    public bool valid_target (string target) {
        try {
            return new Regex ("\\A(i|mi)-[0-9a-f]{8,17}\\z").match (target);
        } catch (RegexError e) {
            return false;
        }
    }

    /** A DNS name or an IPv4 address: what the database host is called from the instance's side. */
    public bool valid_remote_host (string host) {
        if (host == "" || host.length > 253 || host[0] == '-' || host[0] == '.' || host.has_suffix ("..")) {
            return false;
        }

        for (int i = 0; i < host.length; i++) {
            char c = host[i];
            if (!(c.isalnum () || c == '-' || c == '.')) {
                return false;
            }
        }

        return true;
    }

    /**
     * Everything a caller says about a tunnel except which profiles exist (see list_aws_profiles).
     *
     * @return null when it is fine, otherwise why not
     */
    public string? check_ssm_request (string profile, string region, string target, string remote_host, uint remote_port) {
        if (!valid_profile_name (profile)) {
            return "Invalid AWS profile name";
        }

        if (!valid_region (region)) {
            return "Invalid AWS region";
        }

        if (!valid_target (target)) {
            return "Invalid instance ID";
        }

        if (!valid_remote_host (remote_host)) {
            return "Invalid database host";
        }

        if (remote_port == 0 || remote_port > 65535) {
            return "Invalid database port";
        }

        return null;
    }

    /**
     * Profile names from the text of `~/.aws/config` ("[default]", "[profile name]") and `~/.aws/credentials` ("[name]").
     * Only names, never a key, token or any other value. Other sections of the config file ([sso-session ...]) are skipped.
     */
    public string[] parse_aws_profiles (string config_text, string credentials_text) {
        var names = new GLib.GenericSet<string> (str_hash, str_equal);
        foreach (unowned var raw in config_text.split ("\n")) {
            var line = raw.strip ();
            if (!line.has_prefix ("[") || !line.has_suffix ("]")) {
                continue;
            }

            var section = line.substring (1, line.length - 2).strip ();
            if (section == "default") {
                names.add ("default");
            } else if (section.has_prefix ("profile ")) {
                names.add (section.substring (8).strip ());
            }
        }

        foreach (unowned var raw in credentials_text.split ("\n")) {
            var line = raw.strip ();
            if (line.has_prefix ("[") && line.has_suffix ("]")) {
                names.add (line.substring (1, line.length - 2).strip ());
            }
        }

        var sorted = new GLib.GenericArray<string> ();
        foreach (unowned var name in names.get_values ()) {
            if (valid_profile_name (name)) {
                sorted.add (name);
            }
        }

        sorted.sort (GLib.strcmp);
        string[] result = {};
        foreach (unowned var name in sorted) {
            result += name;
        }

        return result;
    }

    private string read_limited (string path) {
        try {
            var file = File.new_for_path (path);
            var info = file.query_info (FileAttribute.STANDARD_SIZE, FileQueryInfoFlags.NONE);
            if (info.get_size () > MAX_CONFIG_BYTES) {
                return "";
            }

            string text;
            FileUtils.get_contents (path, out text);
            return text.make_valid ();
        } catch (Error e) {
            return "";
        }
    }

    /** The user's profiles, from the files the AWS CLI itself reads (AWS_CONFIG_FILE and AWS_SHARED_CREDENTIALS_FILE count). */
    public string[] list_aws_profiles () {
        var home = Environment.get_home_dir ();
        var config = Environment.get_variable ("AWS_CONFIG_FILE") ?? Path.build_filename (home, ".aws", "config");
        var credentials = Environment.get_variable ("AWS_SHARED_CREDENTIALS_FILE")
            ?? Path.build_filename (home, ".aws", "credentials");
        return parse_aws_profiles (read_limited (config), read_limited (credentials));
    }

    /**
     * The command that opens the tunnel: `aws ssm start-session` with the port-forwarding document, started under `setsid`
     * so it leads a process group of its own, and the whole group (the AWS CLI and the Session Manager plugin it starts) can be
     * ended together. The values were checked by check_ssm_request, so the JSON needs no escaping.
     */
    public string[] build_ssm_command (
        string aws, string profile, string region, string target, string remote_host, uint remote_port, uint local_port
    ) {
        var parameters = "{\"host\":[\"%s\"],\"portNumber\":[\"%u\"],\"localPortNumber\":[\"%u\"]}"
            .printf (remote_host, remote_port, local_port);
        string[] command = {
            "setsid", aws, "ssm", "start-session",
            "--target", target,
            "--document-name", SSM_DOCUMENT,
            "--parameters", parameters,
            "--profile", profile
        };
        if (region != "") {
            command += "--region";
            command += region;
        }

        return command;
    }

    /** A TCP port that is free on 127.0.0.1 right now. */
    public uint free_loopback_port () throws Error {
        var socket = new Socket (SocketFamily.IPV4, SocketType.STREAM, SocketProtocol.DEFAULT);
        socket.bind (new InetSocketAddress (new InetAddress.loopback (SocketFamily.IPV4), 0), false);
        var port = ((InetSocketAddress) socket.get_local_address ()).port;
        socket.close ();
        return port;
    }

    /** The last lines of what the AWS CLI printed, as a message: UTF-8, short, no control characters. */
    public string summarize_output (string[] lines) {
        var text = new StringBuilder ();
        int start = int.max (0, lines.length - 4);
        for (int i = start; i < lines.length; i++) {
            var line = lines[i].make_valid ().strip ();
            if (line == "") {
                continue;
            }

            if (text.len > 0) {
                text.append (" ");
            }

            text.append (line);
        }

        // Control characters (escape sequences from a terminal-minded CLI) become spaces
        var clean = new StringBuilder ();
        foreach (unowned var c in text.str.data) {
            clean.append_c (c < 0x20 || c == 0x7f ? ' ' : (char) c);
        }

        var result = clean.str;
        return result.length > 400 ? result.substring (0, 400).make_valid () : result;
    }
}
