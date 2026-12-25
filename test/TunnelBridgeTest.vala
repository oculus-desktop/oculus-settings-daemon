/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon.Utils;

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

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
    assert_true (policy.caller_allowed ("io.github.ellie_commons.sequeler"));
    assert_false (policy.caller_allowed ("net.lutris.Lutris"));
    assert_false (policy.caller_allowed (null));

    // Without a policy file nobody is allowed
    var none = TunnelPolicy.Policy.load (Path.build_filename (root, "missing.conf"));
    assert_false (none.caller_allowed ("io.github.ellie_commons.sequeler"));
}

private void test_validation () {
    assert_null (TunnelPolicy.check_ssm_request ("work", "", "i-0123456789abcdef0", "db.internal", 5432));
    assert_null (TunnelPolicy.check_ssm_request ("default", "eu-west-1", "mi-0123456789abcdef0", "10.0.0.5", 3306));
    assert_null (TunnelPolicy.check_ssm_request ("a.b-c_d@e+f", "us-gov-west-1", "i-01234567", "db", 65535));

    // Profile: one plain word, never an option
    assert_nonnull (TunnelPolicy.check_ssm_request ("", "", "i-0123456789abcdef0", "db", 1));
    assert_nonnull (TunnelPolicy.check_ssm_request ("--profile", "", "i-0123456789abcdef0", "db", 1));
    assert_nonnull (TunnelPolicy.check_ssm_request ("a b", "", "i-0123456789abcdef0", "db", 1));
    assert_nonnull (TunnelPolicy.check_ssm_request ("a;b", "", "i-0123456789abcdef0", "db", 1));
    assert_nonnull (TunnelPolicy.check_ssm_request ("../x", "", "i-0123456789abcdef0", "db", 1));
    assert_nonnull (TunnelPolicy.check_ssm_request (string.nfill (129, 'a'), "", "i-0123456789abcdef0", "db", 1));

    // Region
    assert_true (TunnelPolicy.valid_region (""));
    assert_true (TunnelPolicy.valid_region ("us-east-1"));
    assert_true (TunnelPolicy.valid_region ("cn-north-1"));
    assert_false (TunnelPolicy.valid_region ("--debug"));
    assert_false (TunnelPolicy.valid_region ("us-east-1 --debug"));
    assert_false (TunnelPolicy.valid_region ("US-EAST-1"));
    assert_false (TunnelPolicy.valid_region ("us-east-1\n"));

    // Instance
    assert_false (TunnelPolicy.valid_target (""));
    assert_false (TunnelPolicy.valid_target ("--target"));
    assert_false (TunnelPolicy.valid_target ("i-xyz"));
    assert_false (TunnelPolicy.valid_target ("i-0123456789abcdef0 extra"));
    assert_false (TunnelPolicy.valid_target ("ecs:cluster_task_runtime"));
    assert_false (TunnelPolicy.valid_target ("i-0123456789abcdef0\n"));

    // Database host: a name or an IPv4 address; nothing that breaks out of the JSON or looks like an option
    assert_false (TunnelPolicy.valid_remote_host (""));
    assert_false (TunnelPolicy.valid_remote_host ("-host"));
    assert_false (TunnelPolicy.valid_remote_host (".host"));
    assert_false (TunnelPolicy.valid_remote_host ("a\"],\"x\":[\"b"));
    assert_false (TunnelPolicy.valid_remote_host ("a b"));
    assert_false (TunnelPolicy.valid_remote_host ("a;b"));
    assert_false (TunnelPolicy.valid_remote_host ("db/x"));
    assert_false (TunnelPolicy.valid_remote_host (string.nfill (254, 'a')));

    // Port
    assert_nonnull (TunnelPolicy.check_ssm_request ("work", "", "i-0123456789abcdef0", "db", 0));
    assert_nonnull (TunnelPolicy.check_ssm_request ("work", "", "i-0123456789abcdef0", "db", 65536));
}

private void test_profiles () {
    var config = "[default]\nregion = us-east-1\n\n[profile work]\nsso_session = corp\n[profile  spaced ]\n" +
        "[sso-session corp]\nsso_start_url = https://example.invalid/start\n[services s3]\ns3 =\n  max_concurrent_requests = 10\n" +
        "[profile --evil]\n[profile bad name]\n";
    var credentials = "[default]\naws_access_key_id = AKIAEXAMPLE\naws_secret_access_key = secret\n[ci]\naws_access_key_id = x\n";
    var profiles = TunnelPolicy.parse_aws_profiles (config, credentials);
    string[] expected = { "ci", "default", "spaced", "work" };
    assert_cmpint (profiles.length, CompareOperator.EQ, expected.length);
    for (int i = 0; i < expected.length; i++) {
        assert_true (profiles[i] == expected[i]);
    }

    // Only names come out
    foreach (unowned var name in profiles) {
        assert_false ("AKIA" in name);
        assert_false ("secret" in name);
    }

    assert_cmpint (TunnelPolicy.parse_aws_profiles ("", "").length, CompareOperator.EQ, 0);
}

private void test_profile_files () {
    var root = new_dir ();
    put_file (Path.build_filename (root, "config"), "[profile one]\n");
    put_file (Path.build_filename (root, "credentials"), "[two]\n");
    Environment.set_variable ("AWS_CONFIG_FILE", Path.build_filename (root, "config"), true);
    Environment.set_variable ("AWS_SHARED_CREDENTIALS_FILE", Path.build_filename (root, "credentials"), true);
    var profiles = TunnelPolicy.list_aws_profiles ();
    assert_cmpint (profiles.length, CompareOperator.EQ, 2);
    assert_cmpstr (profiles[0], CompareOperator.EQ, "one");
    assert_cmpstr (profiles[1], CompareOperator.EQ, "two");

    Environment.set_variable ("AWS_CONFIG_FILE", Path.build_filename (root, "missing"), true);
    Environment.set_variable ("AWS_SHARED_CREDENTIALS_FILE", Path.build_filename (root, "missing"), true);
    assert_cmpint (TunnelPolicy.list_aws_profiles ().length, CompareOperator.EQ, 0);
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
    assert_cmpint (command.length, CompareOperator.EQ, expected.length);
    for (int i = 0; i < expected.length; i++) {
        assert_true (command[i] == expected[i]);
    }

    // No region means no --region: the profile's own applies
    var plain = TunnelPolicy.build_ssm_command ("aws", "work", "", "i-0123456789abcdef0", "db", 1, 2);
    assert_cmpint (plain.length, CompareOperator.EQ, expected.length - 2);
    assert_false ("--region" in plain);
}

private void test_free_port () {
    try {
        var port = TunnelPolicy.free_loopback_port ();
        assert_cmpint64 ((int64) port, CompareOperator.GT, 1023);
        assert_cmpint64 ((int64) port, CompareOperator.LE, 65535);
    } catch (Error e) {
        error (e.message);
    }
}

private void test_summarize () {
    assert_cmpstr (TunnelPolicy.summarize_output ({}), CompareOperator.EQ, "");
    assert_cmpstr (TunnelPolicy.summarize_output ({ "", "  " }), CompareOperator.EQ, "");
    assert_cmpstr (TunnelPolicy.summarize_output ({ "The SSO session has expired", "Run aws sso login" }), CompareOperator.EQ, "The SSO session has expired Run aws sso login");
    // Only the last lines, no control characters, and bounded
    assert_false ("one" in TunnelPolicy.summarize_output ({ "one", "two", "three", "four", "five" }));
    assert_cmpstr (TunnelPolicy.summarize_output ({ "a\x1b[31mb" }), CompareOperator.EQ, "a [31mb");
    assert_cmpint (TunnelPolicy.summarize_output ({ string.nfill (1000, 'x') }).length, CompareOperator.LE, 400);
}

private void test_caller_info () {
    var root = new_dir ();
    var info = Path.build_filename (root, "info");
    put_file (info, "[Application]\nname=io.github.ellie_commons.sequeler\n");
    assert_cmpstr (CallerInfo.app_id_from_info_file (info), CompareOperator.EQ, "io.github.ellie_commons.sequeler");
    put_file (info, "[Application]\nname=not valid\n");
    assert_null (CallerInfo.app_id_from_info_file (info));
    assert_null (CallerInfo.app_id_from_info_file (Path.build_filename (root, "none")));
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
