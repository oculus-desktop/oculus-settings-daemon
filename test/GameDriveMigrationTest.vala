/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon.Utils;

private string new_dir () {
    try {
        return DirUtils.make_tmp ("game-drive-test-XXXXXX");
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
    public string root = new_dir ();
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
    assert (found.length == 2);
    assert (found[0] == folder);
    assert (found[1] == m.root + "/z:rw");
    // The real roots are the drives Disks mounts and removable media
    assert (GameDriveMigration.granted_entries (Path.build_filename (m.overrides, "net.lutris.Lutris")).length == 1);
    assert (GameDriveMigration.granted_entries (Path.build_filename (m.root, "missing")).length == 0);
}

private void test_system_folders_are_left_alone () {
    var m = new Machine ();
    m.grant ("net.lutris.Lutris", "filesystems=%s/plain/Games;\n".printf (m.root));
    // The machine's root is no mount here: it resolves to the system mount, so it is ignored
    var drives = m.find ({ "net.lutris.Lutris" });
    assert (drives.length == 0);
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
    assert (drives.length == 1);
    assert (drives[0].uuid == "ABCD-1234");
    assert (drives[0].mount_point == Path.build_filename (m.root, "data"));
    assert (drives[0].device == Path.build_filename (m.root, "dev", "sdb1"));
    assert (!drives[0].flagged);
    assert (drives[0].entries["net.lutris.Lutris"].length == 2);
    assert (drives[0].entries["io.github.gloriouseggroll.openbnet"].length == 1);
    assert (!drives[0].entries.contains ("com.example.NotALauncher"));
}

private void test_flagged_drives_are_cleaned_up () {
    var m = new Machine ();
    var games = Path.build_filename (m.root, "data", "Games");
    m.grant ("net.lutris.Lutris", "shared=network;\nfilesystems=~/Games:create;%s;!/media;\n\n[Environment]\nFOO=bar\n".printf (games));
    put_file (Path.build_filename (m.flags, "ABCD-1234"), "ABCD-1234\n");

    var drives = m.find ({ "net.lutris.Lutris" });
    assert (drives.length == 1 && drives[0].flagged);
    GameDriveMigration.clean_up (m.overrides, drives[0]);

    var text = read_file (Path.build_filename (m.overrides, "net.lutris.Lutris"));
    // Only the drive's folder goes; every other entry, key and group stays
    assert (!text.contains (games));
    assert (text.contains ("filesystems=~/Games:create;!/media;"));
    assert (text.contains ("shared=network;"));
    assert (text.contains ("FOO=bar"));

    // Nothing left to clean up the second time
    assert (m.find ({ "net.lutris.Lutris" }).length == 0);
}

private void test_the_last_entry_removes_the_key () {
    var m = new Machine ();
    var games = Path.build_filename (m.root, "data", "Games");
    m.grant ("net.lutris.Lutris", "filesystems=%s;\n".printf (games));
    try {
        assert (GameDriveMigration.revoke_entries (Path.build_filename (m.overrides, "net.lutris.Lutris"), { games }));
        assert (!GameDriveMigration.revoke_entries (Path.build_filename (m.overrides, "net.lutris.Lutris"), { games }));
    } catch (Error e) {
        error (e.message);
    }
}

private void test_mounts () {
    var info = "20 1 8:2 / / rw - ext4 /dev/sda2 rw\n"
        + "41 20 8:17 / /var/mnt/My\\040Games rw shared:1 - btrfs /dev/sdb1 rw\n"
        + "42 41 8:17 /sub /var/mnt/My\\040Games/sub rw - btrfs /dev/sdb1 rw\n";
    string point, source;
    assert (GameDriveMigration.mount_of ("/var/mnt/My Games/Steam", info, out point, out source));
    assert (point == "/var/mnt/My Games" && source == "/dev/sdb1");
    assert (GameDriveMigration.mount_of ("/var/mnt/My Games/sub/x", info, out point, out source));
    assert (point == "/var/mnt/My Games/sub");
    assert (GameDriveMigration.mount_of ("/var/mnt/Other", info, out point, out source));
    assert (point == "/");
    assert (GameDriveMigration.is_system_mount ("/"));
    assert (GameDriveMigration.is_system_mount ("/var/home/sam"));
    assert (!GameDriveMigration.is_system_mount ("/var/mnt/Data"));
    assert (!GameDriveMigration.is_system_mount ("/run/media/sam/USB"));
}

private void test_launchers () {
    var root = new_dir ();
    var path = Path.build_filename (root, "game-launchers.conf");
    put_file (path, "# comment\ncom.valvesoftware.Steam\n  net.lutris.Lutris \n\n");
    var ids = GameDriveMigration.launcher_ids (path);
    assert (ids.length == 2 && ids[0] == "com.valvesoftware.Steam" && ids[1] == "net.lutris.Lutris");
    assert (GameDriveMigration.launcher_ids (Path.build_filename (root, "missing")).length == 0);
}

public int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/game-drive-migration/granted-entries", test_granted_entries);
    Test.add_func ("/game-drive-migration/system-folders", test_system_folders_are_left_alone);
    Test.add_func ("/game-drive-migration/partition-not-folder", test_the_partition_is_found_not_the_folder);
    Test.add_func ("/game-drive-migration/flagged-cleanup", test_flagged_drives_are_cleaned_up);
    Test.add_func ("/game-drive-migration/last-entry", test_the_last_entry_removes_the_key);
    Test.add_func ("/game-drive-migration/mounts", test_mounts);
    Test.add_func ("/game-drive-migration/launchers", test_launchers);
    return Test.run ();
}
