/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * Fixture tests for the bootc status / upgrade --check parsers.
 */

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
        assert (status.spec_image == "ghcr.io/oculus-desktop/os-image:latest");
        assert (status.booted != null);
        assert (status.booted.version == "45.20261201.0");
        assert (status.booted.short_digest == "aaaaaaaaaaaa");
        assert (status.staged == null);
        assert (status.rollback == null);
    } catch (Error e) {
        error (e.message);
    }

    var check = SettingsDaemon.Utils.BootcStatus.parse_check_output (read_fixture ("check-up-to-date.txt"));
    assert (check.result == SettingsDaemon.Utils.BootcStatus.CheckResult.UP_TO_DATE);
}

void test_update_available () {
    var check = SettingsDaemon.Utils.BootcStatus.parse_check_output (read_fixture ("check-update-available.txt"));
    assert (check.result == SettingsDaemon.Utils.BootcStatus.CheckResult.UPDATE_AVAILABLE);
    assert (check.version == "45.20261203.0");
    assert (check.digest.has_prefix ("sha256:bbbb"));
    // The download is the added layers (1.3 GB), not the whole 4.5 GB image. The fixture is a real
    // snapshot, so it uses no-break spaces between number and unit.
    assert (check.download_size == 1300000000);
    assert (check.total_size == 4500000000);
    assert (check.total_layers == 140);
    assert (check.added_layers == 12);
    assert (check.removed_layers == 12);
    assert (check.removed_size == 1300000000);
}

void test_staged_with_rollback () {
    try {
        var status = SettingsDaemon.Utils.BootcStatus.parse (read_fixture ("status-staged-with-rollback.json"));
        assert (status.booted.version == "45.20261201.0");
        assert (status.staged != null);
        assert (status.staged.version == "45.20261203.0");
        assert (status.staged.short_digest == "bbbbbbbbbbbb");
        assert (status.rollback != null);
        assert (status.rollback.version == "45.20261120.0");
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
    assert (check.result == SettingsDaemon.Utils.BootcStatus.CheckResult.UNKNOWN);
}

void test_progress () {
    assert (SettingsDaemon.Utils.BootcStatus.parse_progress_percent ("Fetching layers 42%") == 42);
    assert (SettingsDaemon.Utils.BootcStatus.parse_progress_percent ("Fetching layers") == -1);
    assert (SettingsDaemon.Utils.BootcStatus.parse_size ("340MB") == 340000000);
    assert (SettingsDaemon.Utils.BootcStatus.parse_size ("1 byte") == 1);
    assert (SettingsDaemon.Utils.BootcStatus.parse_size ("1.0 GiB") == 1073741824);
    assert (SettingsDaemon.Utils.BootcStatus.parse_size ("4.5\u00a0GB") == 4500000000);
    assert (SettingsDaemon.Utils.BootcStatus.parse_size ("20.1\u202fMB") == 20100000);
    assert (SettingsDaemon.Utils.BootcStatus.parse_size ("5 parsecs") == 0);
}

void test_last_segment () {
    // bootc prints blank lines; this used to read past the end of an empty array and crash the daemon.
    assert (SettingsDaemon.Utils.BootcStatus.last_segment ("") == "");
    assert (SettingsDaemon.Utils.BootcStatus.last_segment ("\r") == "");
    assert (SettingsDaemon.Utils.BootcStatus.last_segment ("10%\r20% ") == "20%");
}

void test_progress_event () {
    SettingsDaemon.Utils.BootcStatus.ProgressEvent ev;
    assert (SettingsDaemon.Utils.BootcStatus.parse_progress_event (
        "{\"type\":\"ProgressBytes\",\"task\":\"pulling\",\"description\":\"Pulling Image\",\"id\":\"x\",\"bytesCached\":0,\"bytes\":250,\"bytesTotal\":1000}",
        out ev
    ));
    assert (ev.percentage == 25);
    assert (ev.bytes_remaining == 750);
    assert (ev.description == "Pulling Image");

    assert (!SettingsDaemon.Utils.BootcStatus.parse_progress_event ("{\"type\":\"Start\"}", out ev));
    assert (!SettingsDaemon.Utils.BootcStatus.parse_progress_event ("garbage", out ev));
}

void test_package_diff () {
    var installed = SettingsDaemon.Utils.BootcStatus.parse_package_list ("bash\t5.2-1\nzlib\t1.3-1\nold\t1-1\ngpg-pubkey\tx\n");
    var incoming = SettingsDaemon.Utils.BootcStatus.parse_package_list ("bash 5.2-2\nzlib 1.3-1\nnew 2-1\n");
    var lines = SettingsDaemon.Utils.BootcStatus.diff_packages (installed, incoming);
    assert (lines.length == 3);
    assert (lines[0] == "up: bash 5.2-1 -> 5.2-2");
    assert (lines[1] == "add: new 2-1");
    assert (lines[2] == "rm: old 1-1");
}

void test_pinned_reference () {
    var digest = "sha256:abc";
    assert (SettingsDaemon.Utils.BootcStatus.pinned_reference ("ghcr.io/oculus-desktop/os-image:27.0", digest) == "docker://ghcr.io/oculus-desktop/os-image@sha256:abc");
    assert (SettingsDaemon.Utils.BootcStatus.pinned_reference ("ghcr.io/oculus-desktop/os-image", digest) == "docker://ghcr.io/oculus-desktop/os-image@sha256:abc");
    assert (SettingsDaemon.Utils.BootcStatus.pinned_reference ("localhost:5000/os-image", digest) == "docker://localhost:5000/os-image@sha256:abc");
    assert (SettingsDaemon.Utils.BootcStatus.pinned_reference ("localhost:5000/os-image:27.0@sha256:old", digest) == "docker://localhost:5000/os-image@sha256:abc");
}

void test_rpm_ostree_diff () {
    var lines = SettingsDaemon.Utils.BootcStatus.parse_rpm_ostree_diff (
        "ostree diff commit from: x\nUpgraded:\n  oculus-settings-daemon 27.0-1.fc45 -> 27.0-2.fc45\nAdded:\n  oculus-settings-gamepad-27.0-1.fc45.x86_64\nRemoved:\n  foo-bar-1.0-2.fc45.noarch\n"
    );
    assert (lines.length == 3);
    assert (lines[0] == "up: oculus-settings-daemon 27.0-1.fc45 -> 27.0-2.fc45");
    assert (lines[1] == "add: oculus-settings-gamepad 27.0-1.fc45");
    assert (lines[2] == "rm: foo-bar 1.0-2.fc45");
}

void test_blocked_facts () {
    try {
        var apps = DirUtils.make_tmp ("bootc-apps-XXXXXX");
        assert (DirUtils.create_with_parents (Path.build_filename (apps, "com.example.App", "current"), 0755) == 0);
        // Left behind by an uninstall that kept something: not installed
        assert (DirUtils.create (Path.build_filename (apps, "com.example.Removed"), 0755) == 0);
        var facts = SettingsDaemon.Utils.BootcStatus.blocked_facts (
            "com.example.App\tlibgone.so.1\ncom.example.Removed\tx\nnonsense\n", apps);
        assert (facts.length == 1);
        assert (facts[0] == "blocked: com.example.App\tlibgone.so.1");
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
