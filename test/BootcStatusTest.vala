/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * Fixture tests for the bootc status / upgrade --check parsers.
 */

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

string fixtures_dir;

string read_fixture (string name) {
    string contents;
    try {
        FileUtils.get_contents (Path.build_filename (fixtures_dir, name), out contents);
    } catch (Error e) {
        error ("Cannot read fixture %s: %s", name, e.message);
    }
    return contents;
}

void test_up_to_date () {
    try {
        var status = SettingsDaemon.Utils.BootcStatus.parse (read_fixture ("status-up-to-date.json"));
        assert_cmpstr (status.spec_image, CompareOperator.EQ, "ghcr.io/oculus-desktop/os-image:latest");
        assert_nonnull (status.booted);
        assert_cmpstr (status.booted.version, CompareOperator.EQ, "45.20261201.0");
        assert_cmpstr (status.booted.short_digest, CompareOperator.EQ, "aaaaaaaaaaaa");
        assert_null (status.staged);
        assert_null (status.rollback);
    } catch (Error e) {
        error (e.message);
    }

    var check = SettingsDaemon.Utils.BootcStatus.parse_check_output (read_fixture ("check-up-to-date.txt"));
    assert_cmpint (check.result, CompareOperator.EQ, SettingsDaemon.Utils.BootcStatus.CheckResult.UP_TO_DATE);
}

void test_update_available () {
    var check = SettingsDaemon.Utils.BootcStatus.parse_check_output (read_fixture ("check-update-available.txt"));
    assert_cmpint (check.result, CompareOperator.EQ, SettingsDaemon.Utils.BootcStatus.CheckResult.UPDATE_AVAILABLE);
    assert_cmpstr (check.version, CompareOperator.EQ, "45.20261203.0");
    assert_true (check.digest.has_prefix ("sha256:bbbb"));
    // The download is the added layers (1.3 GB), not the whole 4.5 GB image. The fixture is a real
    // snapshot, so it uses no-break spaces between number and unit.
    assert_cmpint64 ((int64) check.download_size, CompareOperator.EQ, 1300000000);
    assert_cmpint64 ((int64) check.total_size, CompareOperator.EQ, 4500000000);
    assert_cmpint64 ((int64) check.total_layers, CompareOperator.EQ, 140);
    assert_cmpint64 ((int64) check.added_layers, CompareOperator.EQ, 12);
    assert_cmpint64 ((int64) check.removed_layers, CompareOperator.EQ, 12);
    assert_cmpint64 ((int64) check.removed_size, CompareOperator.EQ, 1300000000);
}

void test_staged_with_rollback () {
    try {
        var status = SettingsDaemon.Utils.BootcStatus.parse (read_fixture ("status-staged-with-rollback.json"));
        assert_cmpstr (status.booted.version, CompareOperator.EQ, "45.20261201.0");
        assert_nonnull (status.staged);
        assert_cmpstr (status.staged.version, CompareOperator.EQ, "45.20261203.0");
        assert_cmpstr (status.staged.short_digest, CompareOperator.EQ, "bbbbbbbbbbbb");
        assert_nonnull (status.rollback);
        assert_cmpstr (status.rollback.version, CompareOperator.EQ, "45.20261120.0");
    } catch (Error e) {
        error (e.message);
    }
}

void test_bad_input () {
    try {
        SettingsDaemon.Utils.BootcStatus.parse ("not json");
        assert_not_reached ();
    } catch (Error e) {
        // expected
    }

    var check = SettingsDaemon.Utils.BootcStatus.parse_check_output ("garbage");
    assert_cmpint (check.result, CompareOperator.EQ, SettingsDaemon.Utils.BootcStatus.CheckResult.UNKNOWN);
}

void test_progress () {
    assert_cmpint (SettingsDaemon.Utils.BootcStatus.parse_progress_percent ("Fetching layers 42%"), CompareOperator.EQ, 42);
    assert_cmpint (SettingsDaemon.Utils.BootcStatus.parse_progress_percent ("Fetching layers"), CompareOperator.EQ, -1);
    assert_cmpint64 ((int64) SettingsDaemon.Utils.BootcStatus.parse_size ("340MB"), CompareOperator.EQ, 340000000);
    assert_cmpint64 ((int64) SettingsDaemon.Utils.BootcStatus.parse_size ("1 byte"), CompareOperator.EQ, 1);
    assert_cmpint64 ((int64) SettingsDaemon.Utils.BootcStatus.parse_size ("1.0 GiB"), CompareOperator.EQ, 1073741824);
    assert_cmpint64 ((int64) SettingsDaemon.Utils.BootcStatus.parse_size ("4.5\u00a0GB"), CompareOperator.EQ, 4500000000);
    assert_cmpint64 ((int64) SettingsDaemon.Utils.BootcStatus.parse_size ("20.1\u202fMB"), CompareOperator.EQ, 20100000);
    assert_cmpint64 ((int64) SettingsDaemon.Utils.BootcStatus.parse_size ("5 parsecs"), CompareOperator.EQ, 0);
}

void test_last_segment () {
    // bootc prints blank lines; this used to read past the end of an empty array and crash the daemon.
    assert_cmpstr (SettingsDaemon.Utils.BootcStatus.last_segment (""), CompareOperator.EQ, "");
    assert_cmpstr (SettingsDaemon.Utils.BootcStatus.last_segment ("\r"), CompareOperator.EQ, "");
    assert_cmpstr (SettingsDaemon.Utils.BootcStatus.last_segment ("10%\r20% "), CompareOperator.EQ, "20%");
}

void test_progress_event () {
    SettingsDaemon.Utils.BootcStatus.ProgressEvent ev;
    assert_true (SettingsDaemon.Utils.BootcStatus.parse_progress_event (
        "{\"type\":\"ProgressBytes\",\"task\":\"pulling\",\"description\":\"Pulling Image\",\"id\":\"x\",\"bytesCached\":0,\"bytes\":250,\"bytesTotal\":1000}",
        out ev
    ));
    assert_cmpint64 ((int64) ev.percentage, CompareOperator.EQ, 25);
    assert_cmpint64 ((int64) ev.bytes_remaining, CompareOperator.EQ, 750);
    assert_cmpstr (ev.description, CompareOperator.EQ, "Pulling Image");

    assert_false (SettingsDaemon.Utils.BootcStatus.parse_progress_event ("{\"type\":\"Start\"}", out ev));
    assert_false (SettingsDaemon.Utils.BootcStatus.parse_progress_event ("garbage", out ev));
}

void test_package_diff () {
    var installed = SettingsDaemon.Utils.BootcStatus.parse_package_list ("bash\t5.2-1\nzlib\t1.3-1\nold\t1-1\ngpg-pubkey\tx\n");
    var incoming = SettingsDaemon.Utils.BootcStatus.parse_package_list ("bash 5.2-2\nzlib 1.3-1\nnew 2-1\n");
    var lines = SettingsDaemon.Utils.BootcStatus.diff_packages (installed, incoming);
    assert_cmpint (lines.length, CompareOperator.EQ, 3);
    assert_cmpstr (lines[0], CompareOperator.EQ, "up: bash 5.2-1 -> 5.2-2");
    assert_cmpstr (lines[1], CompareOperator.EQ, "add: new 2-1");
    assert_cmpstr (lines[2], CompareOperator.EQ, "rm: old 1-1");
}

void test_pinned_reference () {
    var digest = "sha256:abc";
    assert_cmpstr (SettingsDaemon.Utils.BootcStatus.pinned_reference ("ghcr.io/oculus-desktop/os-image:27.0", digest), CompareOperator.EQ, "docker://ghcr.io/oculus-desktop/os-image@sha256:abc");
    assert_cmpstr (SettingsDaemon.Utils.BootcStatus.pinned_reference ("ghcr.io/oculus-desktop/os-image", digest), CompareOperator.EQ, "docker://ghcr.io/oculus-desktop/os-image@sha256:abc");
    assert_cmpstr (SettingsDaemon.Utils.BootcStatus.pinned_reference ("localhost:5000/os-image", digest), CompareOperator.EQ, "docker://localhost:5000/os-image@sha256:abc");
    assert_cmpstr (SettingsDaemon.Utils.BootcStatus.pinned_reference ("localhost:5000/os-image:27.0@sha256:old", digest), CompareOperator.EQ, "docker://localhost:5000/os-image@sha256:abc");
}

void test_rpm_ostree_diff () {
    var lines = SettingsDaemon.Utils.BootcStatus.parse_rpm_ostree_diff (
        "ostree diff commit from: x\nUpgraded:\n  oculus-settings-daemon 27.0-1.fc45 -> 27.0-2.fc45\nAdded:\n  oculus-settings-gamepad-27.0-1.fc45.x86_64\nRemoved:\n  foo-bar-1.0-2.fc45.noarch\n"
    );
    assert_cmpint (lines.length, CompareOperator.EQ, 3);
    assert_cmpstr (lines[0], CompareOperator.EQ, "up: oculus-settings-daemon 27.0-1.fc45 -> 27.0-2.fc45");
    assert_cmpstr (lines[1], CompareOperator.EQ, "add: oculus-settings-gamepad 27.0-1.fc45");
    assert_cmpstr (lines[2], CompareOperator.EQ, "rm: foo-bar 1.0-2.fc45");
}

void test_blocked_facts () {
    try {
        var apps = DirUtils.make_tmp ("bootc-apps-XXXXXX");
        assert_cmpint (DirUtils.create_with_parents (Path.build_filename (apps, "com.example.App", "current"), 0755), CompareOperator.EQ, 0);
        // Left behind by an uninstall that kept something: not installed
        assert_cmpint (DirUtils.create (Path.build_filename (apps, "com.example.Removed"), 0755), CompareOperator.EQ, 0);
        var facts = SettingsDaemon.Utils.BootcStatus.blocked_facts (
            "com.example.App\tlibgone.so.1\ncom.example.Removed\tx\nnonsense\n", apps);
        assert_cmpint (facts.length, CompareOperator.EQ, 1);
        assert_cmpstr (facts[0], CompareOperator.EQ, "blocked: com.example.App\tlibgone.so.1");
    } catch (Error e) {
        error ("%s", e.message);
    }
}

int main (string[] args) {
    Test.init (ref args);
    fixtures_dir = args.length > 1 ? args[1] : "fixtures";

    Test.add_func ("/bootc/up-to-date", test_up_to_date);
    Test.add_func ("/bootc/update-available", test_update_available);
    Test.add_func ("/bootc/staged-with-rollback", test_staged_with_rollback);
    Test.add_func ("/bootc/bad-input", test_bad_input);
    Test.add_func ("/bootc/progress", test_progress);
    Test.add_func ("/bootc/last-segment", test_last_segment);
    Test.add_func ("/bootc/progress-event", test_progress_event);
    Test.add_func ("/bootc/rpm-ostree-diff", test_rpm_ostree_diff);
    Test.add_func ("/bootc/package-diff", test_package_diff);
    Test.add_func ("/bootc/pinned-reference", test_pinned_reference);

    Test.add_func ("/bootc/blocked-facts", test_blocked_facts);

    return Test.run ();
}
