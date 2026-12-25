/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon.Utils;

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

private void put_file (string path, string contents) {
    DirUtils.create_with_parents (Path.get_dirname (path), 0755);
    try {
        FileUtils.set_contents (path, contents);
    } catch (FileError e) {
        error (e.message);
    }
}

private string manifest (string app_id, string name, string flags) {
    return "\"AppState\"\n{\n\t\"appid\"\t\t\"%s\"\n\t\"name\"\t\t\"%s\"\n\t\"StateFlags\"\t\t\"%s\"\n}\n".printf (
        app_id, name, flags
    );
}

private string new_home () {
    try {
        return DirUtils.make_tmp ("gaming-test-XXXXXX");
    } catch (FileError e) {
        error (e.message);
    }
}

private void test_vdf () {
    var values = SteamLibrary.parse_vdf (
        "// comment\n\"libraryfolders\" { \"0\" { \"Path\" \"/a b\" \"apps\" { \"10\" \"1\" } } \"1\" { \"path\" \"C:\\\\x \\\"q\\\"\" } }"
    );
    assert_cmpstr (values["libraryfolders/0/path"], CompareOperator.EQ, "/a b");
    assert_cmpstr (values["libraryfolders/0/apps/10"], CompareOperator.EQ, "1");
    assert_cmpstr (values["libraryfolders/1/path"], CompareOperator.EQ, "C:\\x \"q\"");
    assert_cmpint64 ((int64) SteamLibrary.parse_vdf ("\"a\" { \"b").size (), CompareOperator.LE, 1);
}

private void test_manifest () {
    var game = SteamLibrary.parse_manifest (manifest ("620", "Portal 2", "4"));
    assert_cmpstr (game.app_id, CompareOperator.EQ, "620");
    assert_cmpstr (game.name, CompareOperator.EQ, "Portal 2");
    // Still downloading, a tool, and ids that must not reach a command line
    assert_null (SteamLibrary.parse_manifest (manifest ("620", "Portal 2", "1026")));
    assert_null (SteamLibrary.parse_manifest (manifest ("1628350", "Steam Linux Runtime 3.0 (sniper)", "4")));
    assert_null (SteamLibrary.parse_manifest (manifest ("2805730", "Proton 9.0 (Beta)", "4")));
    assert_null (SteamLibrary.parse_manifest (manifest ("228980", "Steamworks Common Redistributables", "4")));
    assert_null (SteamLibrary.parse_manifest (manifest ("620; rm -rf ~", "Bad", "4")));
    assert_null (SteamLibrary.parse_manifest (manifest ("-1", "Bad", "4")));
    assert_null (SteamLibrary.parse_manifest ("not a manifest"));
}

private void test_launchers () {
    var home = new_home ();
    var own = Path.build_filename (home, ".var", "app", SteamLibrary.APP_ID);
    var root = Path.build_filename (own, ".local", "share", "Steam");
    var other = Path.build_filename (home, "otherdrive");
    var applications = Path.build_filename (home, "applications");

    assert_null (SteamLibrary.find_root (home));

    // Steam records the main library by its sandbox path, under $HOME
    put_file (Path.build_filename (root, "steamapps", "libraryfolders.vdf"),
        "\"libraryfolders\" { \"0\" { \"path\" \"%s/.local/share/Steam\" } \"1\" { \"path\" \"%s\" } }".printf (home, other));
    put_file (Path.build_filename (root, "steamapps", "appmanifest_620.acf"), manifest ("620", "Portal 2", "4"));
    put_file (Path.build_filename (other, "steamapps", "appmanifest_70.acf"), manifest ("70", "Half-Life", "4"));
    put_file (Path.build_filename (root, "appcache", "librarycache", "620", "header.jpg"), "art");
    var icon = Path.build_filename (root, "appcache", "librarycache", "620",
        "0123456789012345678901234567890123456789.jpg");
    put_file (icon, "icon");
    // Not ours: must survive
    put_file (Path.build_filename (applications, "other.desktop"), "[Desktop Entry]\n");

    assert_true (SteamLibrary.find_root (home) == root);
    assert_cmpint (SteamLibrary.library_dirs (root, home).length, CompareOperator.EQ, 2);

    var games = SteamLibrary.installed_games (root, home);
    assert_cmpint64 ((int64) games.size (), CompareOperator.EQ, 2);
    SteamLibrary.sync_launchers (games, root, home, applications);

    var portal = Path.build_filename (applications, SteamLibrary.DESKTOP_PREFIX + "620.desktop");
    var entry = new KeyFile ();
    try {
        entry.load_from_file (portal, KeyFileFlags.NONE);
        assert_cmpstr (entry.get_string ("Desktop Entry", "Name"), CompareOperator.EQ, "Portal 2");
        assert_cmpstr (entry.get_string ("Desktop Entry", "Exec"), CompareOperator.EQ, "flatpak run com.valvesoftware.Steam steam://rungameid/620");
        assert_true (entry.get_string ("Desktop Entry", "Icon") == icon);
    } catch (Error e) {
        error (e.message);
    }
    assert_cmpstr (SteamLibrary.icon_for (root, home, "70"), CompareOperator.EQ, SteamLibrary.APP_ID);

    games.remove ("620");
    SteamLibrary.sync_launchers (games, root, home, applications);
    assert_false (FileUtils.test (portal, FileTest.EXISTS));
    assert_true (FileUtils.test (Path.build_filename (applications, SteamLibrary.DESKTOP_PREFIX + "70.desktop"), FileTest.EXISTS));

    games.remove_all ();
    SteamLibrary.sync_launchers (games, null, home, applications);
    assert_false (FileUtils.test (Path.build_filename (applications, SteamLibrary.DESKTOP_PREFIX + "70.desktop"), FileTest.EXISTS));
    assert_true (FileUtils.test (Path.build_filename (applications, "other.desktop"), FileTest.EXISTS));
}

private void test_quiet () {
    var quiet = new GameQuiet ();

    quiet.playing = true;
    quiet.update ();
    assert_true (quiet.do_not_disturb);
    assert_true (quiet.silenced_by_us);
    quiet.playing = false;
    quiet.update ();
    assert_false (quiet.do_not_disturb);
    assert_false (quiet.silenced_by_us);

    // Already on before the game: stays on after it
    quiet.user_changed (true);
    quiet.playing = true;
    quiet.update ();
    quiet.playing = false;
    quiet.update ();
    assert_true (quiet.do_not_disturb);

    // Turned off during the game: a second client must not turn it on again
    quiet.user_changed (false);
    quiet.playing = true;
    quiet.update ();
    quiet.user_changed (false);
    quiet.update ();
    assert_false (quiet.do_not_disturb);

    // Switched off in Settings during a game
    quiet = new GameQuiet ();
    quiet.playing = true;
    quiet.update ();
    quiet.enabled = false;
    quiet.update ();
    assert_false (quiet.do_not_disturb);

    // The daemon restarted after a game ended while it was down
    quiet = new GameQuiet ();
    quiet.do_not_disturb = true;
    quiet.silenced_by_us = true;
    quiet.update ();
    assert_false (quiet.do_not_disturb);
}

private void test_lutris_library () {
    assert_cmpstr (LutrisLibrary.parse_exe ("game:\n  exe: drive_c/A B/Foo Launcher.exe\n  prefix: /x\n"), CompareOperator.EQ, "drive_c/A B/Foo Launcher.exe");
    assert_cmpstr (LutrisLibrary.parse_exe ("game:\n  exe: 'C:\\G\\x.exe'\n"), CompareOperator.EQ, "C:\\G\\x.exe");
    assert_null (LutrisLibrary.parse_exe ("script:\n  game:\n    exe: no.exe\n"));

    assert_cmpstr (LutrisLibrary.wm_class_for ("drive_c/Battle.net/Battle.net Launcher.exe"), CompareOperator.EQ, "battle.net.exe");
    assert_cmpstr (LutrisLibrary.wm_class_for ("C:\\Games\\Witcher3.exe"), CompareOperator.EQ, "witcher3.exe");
    assert_null (LutrisLibrary.wm_class_for ("drive_c/x/Launcher.exe"));
    assert_null (LutrisLibrary.wm_class_for ("/usr/bin/supertux"));

    var home = new_home ();
    var data = LutrisLibrary.data_dir (home);
    var user_data = Path.build_filename (home, ".local", "share");
    var applications = Path.build_filename (user_data, "applications");
    assert_cmpint (LutrisLibrary.installed_games (home).length, CompareOperator.EQ, 0);

    put_file (Path.build_filename (data, "games", "bnet-1.yml"), "game:\n  exe: drive_c/Battle.net Launcher.exe\n");
    Sqlite.Database db;
    assert_cmpint (Sqlite.Database.open (Path.build_filename (data, "pga.db"), out db), CompareOperator.EQ, Sqlite.OK);
    assert_cmpint (db.exec ("CREATE TABLE games (id INTEGER PRIMARY KEY, name TEXT, slug TEXT, runner TEXT, "
                     + "configpath TEXT, installed INTEGER);"
                     + "INSERT INTO games VALUES (1, 'Battle.net', 'battlenet', 'wine', 'bnet-1', 1);"
                     + "INSERT INTO games VALUES (2, 'Removed', 'removed', 'wine', 'x', 0);"
                     + "INSERT INTO games VALUES (3, 'From Steam', 's', 'steam', 'x', 1);"), CompareOperator.EQ, Sqlite.OK);

    var games = LutrisLibrary.installed_games (home);
    assert_cmpint (games.length, CompareOperator.EQ, 1);
    assert_cmpstr (games[0].wm_class, CompareOperator.EQ, "battle.net.exe");

    var own_file = Path.build_filename (applications, "net.lutris.Lutris.battlenet-1.desktop");
    put_file (own_file, "[Desktop Entry]\n");
    LutrisLibrary.sync_launchers (games, user_data);
    var entry = Path.build_filename (applications, "net.lutris.Lutris.game.1.desktop");
    string contents;
    try {
        FileUtils.get_contents (entry, out contents);
    } catch (FileError e) {
        error (e.message);
    }
    assert_true ("Exec=flatpak run net.lutris.Lutris lutris:rungameid/1\n" in contents);
    assert_true ("StartupWMClass=battle.net.exe\n" in contents);
    assert_true ("PrefersNonDefaultGPU=true\n" in contents);
    assert_true ("Icon=net.lutris.Lutris\n" in contents);

    LutrisLibrary.sync_launchers (new GLib.GenericArray<LutrisLibrary.Game> (), user_data);
    assert_false (FileUtils.test (entry, FileTest.EXISTS));
    // Launchers Lutris made itself stay
    assert_true (FileUtils.test (own_file, FileTest.EXISTS));
}

private void test_prefer_discrete_gpu () {
    assert_true (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("flatpak run net.lutris.Lutris lutris:rungameid/1"));
    assert_true (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("env LUTRIS_SKIP_INIT=1 flatpak run net.lutris.Lutris lutris:rungameid/1"));
    assert_true (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("/usr/bin/flatpak run --command=/app/bin/steam com.valvesoftware.Steam @@u %U @@"));
    assert_true (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("steam steam://rungameid/1091500"));
    assert_true (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("xdg-open steam://rungameid/1091500"));
    assert_false (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("flatpak run org.mozilla.firefox %u"));
    assert_false (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("gedit com.valvesoftware.Steam"));
    assert_false (SettingsDaemon.Utils.GameLaunchers.starts_game_app (""));

    string dir;
    try {
        dir = DirUtils.make_tmp ("gpu-XXXXXX");
        var shortcut = Path.build_filename (dir, "net.lutris.foo-1.desktop");
        FileUtils.set_contents (shortcut, "[Desktop Entry]\nType=Application\nName=Foo\n"
                                + "Exec=env LUTRIS_SKIP_INIT=1 flatpak run net.lutris.Lutris lutris:rungameid/1\n");
        FileUtils.chmod (shortcut, 0750);
        var chosen = Path.build_filename (dir, "chosen.desktop");
        var chosen_text = "[Desktop Entry]\nExec=steam\nPrefersNonDefaultGPU=false\n";
        FileUtils.set_contents (chosen, chosen_text);
        var other = Path.build_filename (dir, "other.desktop");
        var other_text = "[Desktop Entry]\nExec=true\n";
        FileUtils.set_contents (other, other_text);

        SettingsDaemon.Utils.GameLaunchers.prefer_discrete_gpu (dir);

        string contents;
        FileUtils.get_contents (shortcut, out contents);
        assert_true ("PrefersNonDefaultGPU=true\n" in contents);
        assert_true ("Name=Foo\n" in contents);
        Posix.Stat info;
        assert_cmpint (Posix.stat (shortcut, out info), CompareOperator.EQ, 0);
        assert_cmpint64 ((int64) ((info.st_mode & 0777)), CompareOperator.EQ, 0750);
        FileUtils.get_contents (chosen, out contents);
        assert_true (contents == chosen_text);
        FileUtils.get_contents (other, out contents);
        assert_true (contents == other_text);

        foreach (unowned var path in new string[] { shortcut, chosen, other }) {
            FileUtils.remove (path);
        }
        DirUtils.remove (dir);
    } catch (Error e) {
        error (e.message);
    }
}

private void test_gpu_choice () {
    var choices = new Variant.parsed ("{'a': ('integrated', 'discrete'), 'b': ('default', 'default')}");
    assert_true (SettingsDaemon.Utils.GpuLaunch.wants_discrete (null, "a", false));
    assert_true (SettingsDaemon.Utils.GpuLaunch.wants_discrete (choices, "other", false));
    assert_true (SettingsDaemon.Utils.GpuLaunch.wants_discrete (choices, "b", true));
    assert_false (SettingsDaemon.Utils.GpuLaunch.wants_discrete (choices, "a", false));
    assert_true (SettingsDaemon.Utils.GpuLaunch.wants_discrete (choices, "a", true));

    var gpus = new Variant.parsed (
        "[{'Default': <true>, 'Environment': <['A', '1', 'B', '1']>}, "
        + "{'Default': <false>, 'Environment': <['B', '2', 'C', '2']>}]"
    );
    var environment = SettingsDaemon.Utils.GpuLaunch.environment_for (gpus, true);
    assert_cmpint (environment.length, CompareOperator.EQ, 4);
    assert_cmpstr (environment[0], CompareOperator.EQ, "B");
    assert_cmpstr (environment[1], CompareOperator.EQ, "2");
    assert_cmpstr (SettingsDaemon.Utils.GpuLaunch.choice_file (gpus, true), CompareOperator.EQ, "A\nB=2\nC=2\n");
    assert_cmpstr (SettingsDaemon.Utils.GpuLaunch.choice_file (gpus, false), CompareOperator.EQ, "A=1\nB=1\nC\n");
}

public static int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/gaming/lutris-library", test_lutris_library);
    Test.add_func ("/steam/vdf", test_vdf);
    Test.add_func ("/steam/manifest", test_manifest);
    Test.add_func ("/steam/launchers", test_launchers);
    Test.add_func ("/gaming/quiet", test_quiet);
    Test.add_func ("/gaming/prefer-discrete-gpu", test_prefer_discrete_gpu);
    Test.add_func ("/gaming/gpu-choice", test_gpu_choice);
    return Test.run ();
}
