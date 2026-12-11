/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon.Utils;

private string new_dir () {
    try {
        return DirUtils.make_tmp ("tunnel-bridge-test-XXXXXX");
    } catch (FileError e) {
        error (e.message);
    }
}

private void put_file (string path, string contents) {
    DirUtils.create_with_parents (Path.get_dirname (path), 0755);
    try {
        FileUtils.set_contents (path, contents);
    } catch (FileError e) {
        error (e.message);
    }
}

private void test_policy () {
    var root = new_dir ();
    var path = Path.build_filename (root, "policy.conf");
    put_file (path, "[Callers]\nApps=io.github.ellie_commons.sequeler;\n");
    var policy = TunnelPolicy.Policy.load (path);
    assert (policy.caller_allowed ("io.github.ellie_commons.sequeler"));
    assert (!policy.caller_allowed ("net.lutris.Lutris"));
    assert (!policy.caller_allowed (null));

    // Without a policy file nobody is allowed
    var none = TunnelPolicy.Policy.load (Path.build_filename (root, "missing.conf"));
    assert (!none.caller_allowed ("io.github.ellie_commons.sequeler"));
}

private void test_validation () {
    assert (TunnelPolicy.check_ssm_request ("work", "", "i-0123456789abcdef0", "db.internal", 5432) == null);
    assert (TunnelPolicy.check_ssm_request ("default", "eu-west-1", "mi-0123456789abcdef0", "10.0.0.5", 3306) == null);
    assert (TunnelPolicy.check_ssm_request ("a.b-c_d@e+f", "us-gov-west-1", "i-01234567", "db", 65535) == null);

    // Profile: one plain word, never an option
    assert (TunnelPolicy.check_ssm_request ("", "", "i-0123456789abcdef0", "db", 1) != null);
    assert (TunnelPolicy.check_ssm_request ("--profile", "", "i-0123456789abcdef0", "db", 1) != null);
    assert (TunnelPolicy.check_ssm_request ("a b", "", "i-0123456789abcdef0", "db", 1) != null);
    assert (TunnelPolicy.check_ssm_request ("a;b", "", "i-0123456789abcdef0", "db", 1) != null);
    assert (TunnelPolicy.check_ssm_request ("../x", "", "i-0123456789abcdef0", "db", 1) != null);
    assert (TunnelPolicy.check_ssm_request (string.nfill (129, 'a'), "", "i-0123456789abcdef0", "db", 1) != null);

    // Region
    assert (TunnelPolicy.valid_region ("") && TunnelPolicy.valid_region ("us-east-1") && TunnelPolicy.valid_region ("cn-north-1"));
    assert (!TunnelPolicy.valid_region ("--debug"));
    assert (!TunnelPolicy.valid_region ("us-east-1 --debug"));
    assert (!TunnelPolicy.valid_region ("US-EAST-1"));
    assert (!TunnelPolicy.valid_region ("us-east-1\n"));

    // Instance
    assert (!TunnelPolicy.valid_target (""));
    assert (!TunnelPolicy.valid_target ("--target"));
    assert (!TunnelPolicy.valid_target ("i-xyz"));
    assert (!TunnelPolicy.valid_target ("i-0123456789abcdef0 extra"));
    assert (!TunnelPolicy.valid_target ("ecs:cluster_task_runtime"));
    assert (!TunnelPolicy.valid_target ("i-0123456789abcdef0\n"));

    // Database host: a name or an IPv4 address; nothing that breaks out of the JSON or looks like an option
    assert (!TunnelPolicy.valid_remote_host (""));
    assert (!TunnelPolicy.valid_remote_host ("-host"));
    assert (!TunnelPolicy.valid_remote_host (".host"));
    assert (!TunnelPolicy.valid_remote_host ("a\"],\"x\":[\"b"));
    assert (!TunnelPolicy.valid_remote_host ("a b"));
    assert (!TunnelPolicy.valid_remote_host ("a;b"));
    assert (!TunnelPolicy.valid_remote_host ("db/x"));
    assert (!TunnelPolicy.valid_remote_host (string.nfill (254, 'a')));

    // Port
    assert (TunnelPolicy.check_ssm_request ("work", "", "i-0123456789abcdef0", "db", 0) != null);
    assert (TunnelPolicy.check_ssm_request ("work", "", "i-0123456789abcdef0", "db", 65536) != null);
}

private void test_profiles () {
    var config = "[default]\nregion = us-east-1\n\n[profile work]\nsso_session = corp\n[profile  spaced ]\n" +
        "[sso-session corp]\nsso_start_url = https://example.invalid/start\n[services s3]\ns3 =\n  max_concurrent_requests = 10\n" +
        "[profile --evil]\n[profile bad name]\n";
    var credentials = "[default]\naws_access_key_id = AKIAEXAMPLE\naws_secret_access_key = secret\n[ci]\naws_access_key_id = x\n";
    var profiles = TunnelPolicy.parse_aws_profiles (config, credentials);
    string[] expected = { "ci", "default", "spaced", "work" };
    assert (profiles.length == expected.length);
    for (int i = 0; i < expected.length; i++) {
        assert (profiles[i] == expected[i]);
    }

    // Only names come out
    foreach (unowned var name in profiles) {
        assert (!("AKIA" in name) && !("secret" in name));
    }

    assert (TunnelPolicy.parse_aws_profiles ("", "").length == 0);
}

private void test_profile_files () {
    var root = new_dir ();
    put_file (Path.build_filename (root, "config"), "[profile one]\n");
    put_file (Path.build_filename (root, "credentials"), "[two]\n");
    Environment.set_variable ("AWS_CONFIG_FILE", Path.build_filename (root, "config"), true);
    Environment.set_variable ("AWS_SHARED_CREDENTIALS_FILE", Path.build_filename (root, "credentials"), true);
    var profiles = TunnelPolicy.list_aws_profiles ();
    assert (profiles.length == 2 && profiles[0] == "one" && profiles[1] == "two");

    Environment.set_variable ("AWS_CONFIG_FILE", Path.build_filename (root, "missing"), true);
    Environment.set_variable ("AWS_SHARED_CREDENTIALS_FILE", Path.build_filename (root, "missing"), true);
    assert (TunnelPolicy.list_aws_profiles ().length == 0);
}

private void test_command () {
    var command = TunnelPolicy.build_ssm_command ("aws", "work", "eu-west-1", "i-0123456789abcdef0", "db.internal", 5432, 40123);
    string[] expected = {
        "setsid", "aws", "ssm", "start-session",
        "--target", "i-0123456789abcdef0",
        "--document-name", "AWS-StartPortForwardingSessionToRemoteHost",
        "--parameters", "{\"host\":[\"db.internal\"],\"portNumber\":[\"5432\"],\"localPortNumber\":[\"40123\"]}",
        "--profile", "work",
        "--region", "eu-west-1"
    };
    assert (command.length == expected.length);
    for (int i = 0; i < expected.length; i++) {
        assert (command[i] == expected[i]);
    }

    // No region means no --region: the profile's own applies
    var plain = TunnelPolicy.build_ssm_command ("aws", "work", "", "i-0123456789abcdef0", "db", 1, 2);
    assert (plain.length == expected.length - 2);
    assert (!("--region" in plain));
}

private void test_free_port () {
    try {
        var port = TunnelPolicy.free_loopback_port ();
        assert (port > 1023 && port <= 65535);
    } catch (Error e) {
        error (e.message);
    }
}

private void test_summarize () {
    assert (TunnelPolicy.summarize_output ({}) == "");
    assert (TunnelPolicy.summarize_output ({ "", "  " }) == "");
    assert (TunnelPolicy.summarize_output ({ "The SSO session has expired", "Run aws sso login" }) ==
        "The SSO session has expired Run aws sso login");
    // Only the last lines, no control characters, and bounded
    assert (!("one" in TunnelPolicy.summarize_output ({ "one", "two", "three", "four", "five" })));
    assert (TunnelPolicy.summarize_output ({ "a\x1b[31mb" }) == "a [31mb");
    assert (TunnelPolicy.summarize_output ({ string.nfill (1000, 'x') }).length <= 400);
}

private void test_caller_info () {
    var root = new_dir ();
    var info = Path.build_filename (root, "info");
    put_file (info, "[Application]\nname=io.github.ellie_commons.sequeler\n");
    assert (CallerInfo.app_id_from_info_file (info) == "io.github.ellie_commons.sequeler");
    put_file (info, "[Application]\nname=not valid\n");
    assert (CallerInfo.app_id_from_info_file (info) == null);
    assert (CallerInfo.app_id_from_info_file (Path.build_filename (root, "none")) == null);
}

public int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/tunnel-bridge/policy", test_policy);
    Test.add_func ("/tunnel-bridge/validation", test_validation);
    Test.add_func ("/tunnel-bridge/profiles", test_profiles);
    Test.add_func ("/tunnel-bridge/profile-files", test_profile_files);
    Test.add_func ("/tunnel-bridge/command", test_command);
    Test.add_func ("/tunnel-bridge/free-port", test_free_port);
    Test.add_func ("/tunnel-bridge/summarize", test_summarize);
    Test.add_func ("/tunnel-bridge/caller-info", test_caller_info);
    return Test.run ();
}
