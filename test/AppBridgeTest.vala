/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon.Utils;

private string new_dir () {
    try {
        return DirUtils.make_tmp ("app-bridge-test-XXXXXX");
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

private AppBridgePolicy.Policy make_policy (string root) {
    var path = Path.build_filename (root, "policy.conf");
    put_file (
        path,
        "[Callers]\nApps=net.lutris.Lutris;\n[Launchers]\nApps=com.valvesoftware.Steam;\n" +
        "[GamesFolders]\nApps=net.lutris.Lutris;org.xodusgaming.nexus;io.github.gloriouseggroll.openbnet;\n"
    );
    return AppBridgePolicy.Policy.load (path);
}

private void install_app (string system, string id, string? categories) {
    DirUtils.create_with_parents (Path.build_filename (system, "app", id, "x86_64", "stable"), 0755);
    FileUtils.symlink ("x86_64/stable", Path.build_filename (system, "app", id, "current"));
    if (categories != null) {
        put_file (
            Path.build_filename (system, "exports", "share", "applications", id + ".desktop"),
            "[Desktop Entry]\nName=%s game\nCategories=%s\n".printf (id, categories)
        );
    }
}

private void test_policy () {
    var root = new_dir ();
    var policy = make_policy (root);
    assert (policy.caller_allowed ("net.lutris.Lutris"));
    assert (!policy.caller_allowed ("org.example.Other"));
    assert (!policy.caller_allowed (null));
    assert (policy.is_launcher ("com.valvesoftware.Steam"));
    assert (!policy.is_launcher ("org.example.Game"));

    // Without a policy file nobody is allowed
    var none = AppBridgePolicy.Policy.load (Path.build_filename (root, "missing.conf"));
    assert (!none.caller_allowed ("net.lutris.Lutris"));
    assert (!none.games_folder_allowed ("net.lutris.Lutris"));

    // Games folders are their own list: being a caller is not enough, and neither is being a launcher
    assert (policy.games_folder_allowed ("net.lutris.Lutris"));
    assert (policy.games_folder_allowed ("org.xodusgaming.nexus"));
    assert (policy.games_folder_allowed ("io.github.gloriouseggroll.openbnet"));
    assert (!policy.games_folder_allowed ("com.valvesoftware.Steam"));
    assert (!policy.games_folder_allowed ("org.example.Other"));
    assert (!policy.games_folder_allowed (null));
}

private string make_drive (string root, string name) {
    var drive = Path.build_filename (root, "var-mnt", name);
    DirUtils.create_with_parents (Path.build_filename (drive, "Games"), 0755);
    return drive;
}

private void test_games_folder () {
    var root = new_dir ();
    var mnt = Path.build_filename (root, "var-mnt");
    var drive = make_drive (root, "Data");
    string[] roots = { mnt, Path.build_filename (root, "does-not-exist") };
    string resolved;

    // A folder on a drive is fine; the answer is the real path
    assert (AppBridgePolicy.check_games_folder (Path.build_filename (drive, "Games"), roots, out resolved) == null);
    assert (resolved == Path.build_filename (Posix.realpath (drive), "Games"));

    // The root itself, a path above it, the system and the home folder are not
    assert (AppBridgePolicy.check_games_folder (mnt, roots, out resolved) != null);
    assert (AppBridgePolicy.check_games_folder (root, roots, out resolved) != null);
    assert (AppBridgePolicy.check_games_folder ("/", roots, out resolved) != null);
    assert (AppBridgePolicy.check_games_folder ("/usr", roots, out resolved) != null);
    assert (AppBridgePolicy.check_games_folder (Environment.get_home_dir (), roots, out resolved) != null);

    // Not absolute, empty, missing, a file
    assert (AppBridgePolicy.check_games_folder ("", roots, out resolved) != null);
    assert (AppBridgePolicy.check_games_folder ("Games", roots, out resolved) != null);
    assert (AppBridgePolicy.check_games_folder (Path.build_filename (drive, "missing"), roots, out resolved) != null);
    var file = Path.build_filename (drive, "file");
    put_file (file, "x");
    assert (AppBridgePolicy.check_games_folder (file, roots, out resolved) != null);

    // A symlink out of the drive is judged by where it leads, and `..` cannot climb out either
    var link = Path.build_filename (drive, "out");
    FileUtils.symlink ("/usr", link);
    assert (AppBridgePolicy.check_games_folder (link, roots, out resolved) != null);
    assert (AppBridgePolicy.check_games_folder (Path.build_filename (drive, "Games", "..", "..", ".."), roots, out resolved) != null);

    // Characters that Flatpak's syntax or a keyfile would read as something else
    foreach (unowned var name in new string[] { "a;b", "a:ro", "a\nb", "a\\b" }) {
        var odd = Path.build_filename (drive, name);
        DirUtils.create_with_parents (odd, 0755);
        assert (AppBridgePolicy.check_games_folder (odd, roots, out resolved) != null);
    }

    // The real roots are what the daemon uses
    assert ("/var/mnt" in AppBridgePolicy.GAMES_FOLDER_ROOTS);
    assert ("/run/media" in AppBridgePolicy.GAMES_FOLDER_ROOTS);
    assert ("/media" in AppBridgePolicy.GAMES_FOLDER_ROOTS);
    assert (!("/" in AppBridgePolicy.GAMES_FOLDER_ROOTS));
}

private string read_overrides (string path) {
    string text;
    try {
        FileUtils.get_contents (path, out text);
    } catch (FileError e) {
        error (e.message);
    }

    return text;
}

private void test_grant_folder () {
    var root = new_dir ();
    var file = AppBridgePolicy.overrides_path ("net.lutris.Lutris", root);
    assert (file == Path.build_filename (root, "flatpak", "overrides", "net.lutris.Lutris"));

    try {
        // The first override of an app makes the file and its folder
        assert (AppBridgePolicy.grant_folder (file, "/var/mnt/Data/Games"));
        assert (read_overrides (file).contains ("filesystems=/var/mnt/Data/Games;"));

        // Granting twice changes nothing
        assert (!AppBridgePolicy.grant_folder (file, "/var/mnt/Data/Games"));

        // Others keep their place: another folder, other keys, other groups
        put_file (file, "[Context]\nshared=network;\nfilesystems=~/Games:create;!/media;\n\n[Environment]\nFOO=bar\n");
        assert (AppBridgePolicy.grant_folder (file, "/var/mnt/Data/Games"));
        var text = read_overrides (file);
        assert (text.contains ("shared=network;"));
        assert (text.contains ("filesystems=~/Games:create;!/media;/var/mnt/Data/Games;"));
        assert (text.contains ("FOO=bar"));

        // The user's own read-only or denied entry for the same folder gives way to the grant
        put_file (file, "[Context]\nfilesystems=/var/mnt/Data/Games:ro;!/var/mnt/Data/Games;/media;\n");
        assert (AppBridgePolicy.grant_folder (file, "/var/mnt/Data/Games"));
        assert (read_overrides (file).contains ("filesystems=/media;/var/mnt/Data/Games;"));

        // Already writable by the user's own override
        put_file (file, "[Context]\nfilesystems=/var/mnt/Data/Games:rw;\n");
        assert (!AppBridgePolicy.grant_folder (file, "/var/mnt/Data/Games"));
    } catch (Error e) {
        error (e.message);
    }
}

private void test_restart_args () {
    assert (AppBridgePolicy.check_restart_args ({}) == null);
    assert (AppBridgePolicy.check_restart_args ({ "lutris:install/battlenet" }) == null);

    // Nothing that Flatpak or the app could read as an option
    assert (AppBridgePolicy.check_restart_args ({ "--filesystem=host" }) != null);
    assert (AppBridgePolicy.check_restart_args ({ "-v" }) != null);
    assert (AppBridgePolicy.check_restart_args ({ "ok", "--command=sh" }) != null);
    assert (AppBridgePolicy.check_restart_args ({ "" }) != null);

    string[] many = {};
    for (int i = 0; i <= AppBridgePolicy.MAX_RESTART_ARGS; i++) {
        many += "a";
    }
    assert (AppBridgePolicy.check_restart_args (many) != null);
    assert (AppBridgePolicy.check_restart_args ({ string.nfill (AppBridgePolicy.MAX_RESTART_ARG_BYTES, 'a') }) != null);

    // It is the caller's own app that starts again, and its words stay behind the app ID
    var command = AppBridgePolicy.build_command ("net.lutris.Lutris", "", "", "", { "lutris:install/battlenet" });
    string[] expected = { "flatpak", "run", "net.lutris.Lutris", "lutris:install/battlenet" };
    assert (command.length == expected.length);
    for (int i = 0; i < expected.length; i++) {
        assert (command[i] == expected[i]);
    }
}

private void test_selection_and_args () {
    assert (AppBridgePolicy.check_selection ("", "", "") == null);
    assert (AppBridgePolicy.check_selection ("x86_64", "stable", "user") == null);
    assert (AppBridgePolicy.check_selection ("x86_64", "stable", "system") == null);
    assert (AppBridgePolicy.check_selection ("", "", "other") != null);
    assert (AppBridgePolicy.check_selection ("", "--filesystem=host", "") != null);
    assert (AppBridgePolicy.check_selection ("-x", "", "") != null);
    assert (AppBridgePolicy.check_selection ("", "a b", "") != null);
    assert (AppBridgePolicy.check_selection ("", "../x", "") != null);

    assert (AppBridgePolicy.check_args ({ "--fullscreen", "game" }) == null);
    string[] many = {};
    for (int i = 0; i <= AppBridgePolicy.MAX_ARGS; i++) {
        many += "a";
    }
    assert (AppBridgePolicy.check_args (many) != null);
}

private void test_command () {
    // The caller's words stay behind the app ID, where Flatpak hands them to the app
    var command = AppBridgePolicy.build_command (
        "org.example.Game", "x86_64", "stable", "user", { "--filesystem=host", "--command=sh" }
    );
    string[] expected = {
        "flatpak", "run", "--user", "--arch=x86_64", "--branch=stable", "org.example.Game",
        "--filesystem=host", "--command=sh"
    };
    assert (command.length == expected.length);
    for (int i = 0; i < expected.length; i++) {
        assert (command[i] == expected[i]);
    }

    var plain = AppBridgePolicy.build_command ("org.example.Game", "", "", "", {});
    assert (plain.length == 3 && plain[2] == "org.example.Game");
}

private void test_launchable () {
    var root = new_dir ();
    var system = Path.build_filename (root, "flatpak");
    Environment.set_variable ("FLATPAK_SYSTEM_DIR", system, true);
    Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (root, "data"), true);

    var policy = make_policy (root);
    install_app (system, "org.example.Game", "Game;ActionGame;");
    install_app (system, "org.example.Editor", "Utility;");
    install_app (system, "org.example.NoEntry", null);
    install_app (system, "com.valvesoftware.Steam", "Network;");

    assert (AppBridgePolicy.launchable (policy, "org.example.Game"));
    assert (AppBridgePolicy.launchable (policy, "com.valvesoftware.Steam"));
    assert (!AppBridgePolicy.launchable (policy, "org.example.Editor"));
    assert (!AppBridgePolicy.launchable (policy, "org.example.NoEntry"));
    assert (!AppBridgePolicy.launchable (policy, "org.example.NotInstalled"));

    var entries = AppBridgePolicy.list_apps (policy);
    assert (entries.length == 2);
    foreach (unowned var entry in entries) {
        assert (entry.id == "org.example.Game" || entry.id == "com.valvesoftware.Steam");
        assert (entry.installation == "system");
        assert (entry.branch == "stable");
    }
}

private void test_steam_account () {
    var home = new_dir ();
    string id, persona;
    assert (!AppBridgePolicy.steam_account (home, out id, out persona));

    var steam = Path.build_filename (home, ".var", "app", "com.valvesoftware.Steam", ".local", "share", "Steam");
    DirUtils.create_with_parents (Path.build_filename (steam, "steamapps"), 0755);
    put_file (Path.build_filename (steam, "config", "loginusers.vdf"),
        "\"users\"\n{\n\t\"76561198000000001\"\n\t{\n\t\t\"AccountName\"\t\"old\"\n\t\t\"PersonaName\"\t\"Old\"\n" +
        "\t\t\"MostRecent\"\t\"0\"\n\t}\n\t\"76561198000000002\"\n\t{\n\t\t\"AccountName\"\t\"login\"\n" +
        "\t\t\"PersonaName\"\t\"Player Two\"\n\t\t\"MostRecent\"\t\"1\"\n\t}\n}\n");

    assert (AppBridgePolicy.steam_account (home, out id, out persona));
    assert (id == "76561198000000002");
    assert (persona == "Player Two");
}

private void test_caller_info () {
    var root = new_dir ();
    var info = Path.build_filename (root, "info");
    put_file (info, "[Application]\nname=net.lutris.Lutris\n");
    assert (CallerInfo.app_id_from_info_file (info) == "net.lutris.Lutris");
    put_file (info, "[Application]\nname=not valid\n");
    assert (CallerInfo.app_id_from_info_file (info) == null);
    assert (CallerInfo.app_id_from_info_file (Path.build_filename (root, "none")) == null);
}

public int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/app-bridge/policy", test_policy);
    Test.add_func ("/app-bridge/selection-and-args", test_selection_and_args);
    Test.add_func ("/app-bridge/command", test_command);
    Test.add_func ("/app-bridge/launchable", test_launchable);
    Test.add_func ("/app-bridge/steam-account", test_steam_account);
    Test.add_func ("/app-bridge/caller-info", test_caller_info);
    Test.add_func ("/app-bridge/games-folder", test_games_folder);
    Test.add_func ("/app-bridge/grant-folder", test_grant_folder);
    Test.add_func ("/app-bridge/restart-args", test_restart_args);
    return Test.run ();
}
