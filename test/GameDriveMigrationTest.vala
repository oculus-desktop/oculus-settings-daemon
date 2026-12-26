/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon.Utils;

private void put_file (string path, string contents) {
    DirUtils.create_with_parents (Path.get_dirname (path), 0755);
    try {
        FileUtils.set_contents (path, contents);
    } catch (FileError e) {
        error (e.message);
    }
}

private string read_file (string path) {
    string text;
    try {
        FileUtils.get_contents (path, out text);
    } catch (FileError e) {
        error (e.message);
    }

    return text;
}

// A computer: the system volume, and a second drive mounted at <root>/data (UUID ABCD-1234, device <root>/dev/sdb1)
private class Machine {
    public string root = test_dir;
    public string overrides;
    public string flags;
    public string by_uuid;
    public string mountinfo;
    public string[] roots;

    public Machine () {
        overrides = Path.build_filename (root, "overrides");
        flags = Path.build_filename (root, "flags");
        by_uuid = Path.build_filename (root, "by-uuid");
        put_file (Path.build_filename (root, "dev", "sdb1"), "");
        put_file (Path.build_filename (root, "dev", "sda2"), "");
        DirUtils.create_with_parents (by_uuid, 0755);
        FileUtils.symlink (Path.build_filename (root, "dev", "sdb1"), Path.build_filename (by_uuid, "ABCD-1234"));
        FileUtils.symlink (Path.build_filename (root, "dev", "sda2"), Path.build_filename (by_uuid, "SYSTEM-0001"));
        DirUtils.create_with_parents (Path.build_filename (root, "data", "Games"), 0755);
        DirUtils.create_with_parents (Path.build_filename (root, "data", "Other"), 0755);
        DirUtils.create_with_parents (Path.build_filename (root, "plain", "Games"), 0755);
        mountinfo = "20 1 8:2 / / rw - ext4 %s rw\n".printf (Path.build_filename (root, "dev", "sda2"))
            + "40 20 8:17 / %s rw shared:1 - ext4 %s rw\n".printf (Path.build_filename (root, "data"), Path.build_filename (root, "dev", "sdb1"));
        roots = { root + "/" };
    }

    public void grant (string app_id, string contents) {
        put_file (Path.build_filename (overrides, app_id), "[Context]\n" + contents);
    }

    public GLib.GenericArray<GameDriveMigration.Drive> find (string[] apps) {
        // The system volume is "/" in real life; here it is the machine's root, which is not a mount of its own
        return GameDriveMigration.find (overrides, apps, mountinfo, flags, by_uuid, roots);
    }
}

private void test_granted_entries () {
    var m = new Machine ();
    var folder = Path.build_filename (m.root, "data", "Games");
    m.grant ("net.lutris.Lutris",
             "filesystems=~/Games:create;%s;!%s/x;%s/y:ro;%s/z:rw;/var/mnt/a;b;%s/semi\\;colon;\n".printf (folder, m.root, m.root, m.root, m.root));
    var found = GameDriveMigration.granted_entries (Path.build_filename (m.overrides, "net.lutris.Lutris"), m.roots);
    // The home folder, a denial and a read-only entry are not folders to write games to
    assert_cmpint (found.length, CompareOperator.EQ, 2);
    assert_true (found[0] == folder);
    assert_true (found[1] == m.root + "/z:rw");
    // The real roots are the drives Disks mounts and removable media
    assert_cmpint (GameDriveMigration.granted_entries (Path.build_filename (m.overrides, "net.lutris.Lutris")).length, CompareOperator.EQ, 1);
    assert_cmpint (GameDriveMigration.granted_entries (Path.build_filename (m.root, "missing")).length, CompareOperator.EQ, 0);
}

private void test_system_folders_are_left_alone () {
    var m = new Machine ();
    m.grant ("net.lutris.Lutris", "filesystems=%s/plain/Games;\n".printf (m.root));
    // The machine's root is no mount here: it resolves to the system mount, so it is ignored
    var drives = m.find ({ "net.lutris.Lutris" });
    assert_cmpint (drives.length, CompareOperator.EQ, 0);
}

private void test_the_partition_is_found_not_the_folder () {
    var m = new Machine ();
    var games = Path.build_filename (m.root, "data", "Games");
    var other = Path.build_filename (m.root, "data", "Other");
    m.grant ("net.lutris.Lutris", "filesystems=%s;%s:create;\n".printf (games, other));
    m.grant ("io.github.gloriouseggroll.openbnet", "filesystems=%s;\n".printf (games));
    m.grant ("com.example.NotALauncher", "filesystems=%s;\n".printf (games));

    var drives = m.find ({ "net.lutris.Lutris", "io.github.gloriouseggroll.openbnet", "org.xodusgaming.nexus" });
    // Two folders and two apps on one partition: one drive
    assert_cmpint (drives.length, CompareOperator.EQ, 1);
    assert_cmpstr (drives[0].uuid, CompareOperator.EQ, "ABCD-1234");
    assert_true (drives[0].mount_point == Path.build_filename (m.root, "data"));
    assert_true (drives[0].device == Path.build_filename (m.root, "dev", "sdb1"));
    assert_false (drives[0].flagged);
    assert_cmpint (drives[0].entries["net.lutris.Lutris"].length, CompareOperator.EQ, 2);
    assert_cmpint (drives[0].entries["io.github.gloriouseggroll.openbnet"].length, CompareOperator.EQ, 1);
    assert_false (drives[0].entries.contains ("com.example.NotALauncher"));
}

private void test_flagged_drives_are_cleaned_up () {
    var m = new Machine ();
    var games = Path.build_filename (m.root, "data", "Games");
    m.grant ("net.lutris.Lutris", "shared=network;\nfilesystems=~/Games:create;%s;!/media;\n\n[Environment]\nFOO=bar\n".printf (games));
    put_file (Path.build_filename (m.flags, "ABCD-1234"), "ABCD-1234\n");

    var drives = m.find ({ "net.lutris.Lutris" });
    assert_cmpint (drives.length, CompareOperator.EQ, 1);
    assert_true (drives[0].flagged);
    GameDriveMigration.clean_up (m.overrides, drives[0]);

    var text = read_file (Path.build_filename (m.overrides, "net.lutris.Lutris"));
    // Only the drive's folder goes; every other entry, key and group stays
    assert_false (text.contains (games));
    assert_true (text.contains ("filesystems=~/Games:create;!/media;"));
    assert_true (text.contains ("shared=network;"));
    assert_true (text.contains ("FOO=bar"));

    // Nothing left to clean up the second time
    assert_cmpint (m.find ({ "net.lutris.Lutris" }).length, CompareOperator.EQ, 0);
}

private void test_the_last_entry_removes_the_key () {
    var m = new Machine ();
    var games = Path.build_filename (m.root, "data", "Games");
    m.grant ("net.lutris.Lutris", "filesystems=%s;\n".printf (games));
    try {
        assert_true (GameDriveMigration.revoke_entries (Path.build_filename (m.overrides, "net.lutris.Lutris"), { games }));
        assert_false (GameDriveMigration.revoke_entries (Path.build_filename (m.overrides, "net.lutris.Lutris"), { games }));
    } catch (Error e) {
        error (e.message);
    }
}

private void test_mounts () {
    var info = "20 1 8:2 / / rw - ext4 /dev/sda2 rw\n"
        + "41 20 8:17 / /var/mnt/My\\040Games rw shared:1 - btrfs /dev/sdb1 rw\n"
        + "42 41 8:17 /sub /var/mnt/My\\040Games/sub rw - btrfs /dev/sdb1 rw\n";
    string point, source;
    assert_true (GameDriveMigration.mount_of ("/var/mnt/My Games/Steam", info, out point, out source));
    assert_cmpstr (point, CompareOperator.EQ, "/var/mnt/My Games");
    assert_cmpstr (source, CompareOperator.EQ, "/dev/sdb1");
    assert_true (GameDriveMigration.mount_of ("/var/mnt/My Games/sub/x", info, out point, out source));
    assert_cmpstr (point, CompareOperator.EQ, "/var/mnt/My Games/sub");
    assert_true (GameDriveMigration.mount_of ("/var/mnt/Other", info, out point, out source));
    assert_cmpstr (point, CompareOperator.EQ, "/");
    assert_true (GameDriveMigration.is_system_mount ("/"));
    assert_true (GameDriveMigration.is_system_mount ("/var/home/sam"));
    assert_false (GameDriveMigration.is_system_mount ("/var/mnt/Data"));
    assert_false (GameDriveMigration.is_system_mount ("/run/media/sam/USB"));
}

private void test_launchers () {
    var root = test_dir;
    var path = Path.build_filename (root, "game-launchers.conf");
    put_file (path, "# comment\ncom.valvesoftware.Steam\n  net.lutris.Lutris \n\n");
    var ids = GameDriveMigration.launcher_ids (path);
    assert_cmpint (ids.length, CompareOperator.EQ, 2);
    assert_cmpstr (ids[0], CompareOperator.EQ, "com.valvesoftware.Steam");
    assert_cmpstr (ids[1], CompareOperator.EQ, "net.lutris.Lutris");
    assert_cmpint (GameDriveMigration.launcher_ids (Path.build_filename (root, "missing")).length, CompareOperator.EQ, 0);
}

public int main (string[] args) {
    Test.init (ref args);
    var game_drive_migration = new TestSuite ("game-drive-migration");
    TempDirFixture.add (game_drive_migration, "granted-entries", test_granted_entries);
    TempDirFixture.add (game_drive_migration, "system-folders", test_system_folders_are_left_alone);
    TempDirFixture.add (game_drive_migration, "partition-not-folder", test_the_partition_is_found_not_the_folder);
    TempDirFixture.add (game_drive_migration, "flagged-cleanup", test_flagged_drives_are_cleaned_up);
    TempDirFixture.add (game_drive_migration, "last-entry", test_the_last_entry_removes_the_key);
    TempDirFixture.add (game_drive_migration, "launchers", test_launchers);
    TestSuite.get_root ().add_suite ((owned) game_drive_migration);
    Test.add_func ("/game-drive-migration/mounts", test_mounts);
    return Test.run ();
}
