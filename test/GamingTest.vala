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
    assert (values["libraryfolders/0/path"] == "/a b");
    assert (values["libraryfolders/0/apps/10"] == "1");
    assert (values["libraryfolders/1/path"] == "C:\\x \"q\"");
    assert (SteamLibrary.parse_vdf ("\"a\" { \"b").size () <= 1);
}

private void test_manifest () {
    var game = SteamLibrary.parse_manifest (manifest ("620", "Portal 2", "4"));
    assert (game.app_id == "620" && game.name == "Portal 2");
    // Still downloading, a tool, and ids that must not reach a command line
    assert (SteamLibrary.parse_manifest (manifest ("620", "Portal 2", "1026")) == null);
    assert (SteamLibrary.parse_manifest (manifest ("1628350", "Steam Linux Runtime 3.0 (sniper)", "4")) == null);
    assert (SteamLibrary.parse_manifest (manifest ("2805730", "Proton 9.0 (Beta)", "4")) == null);
    assert (SteamLibrary.parse_manifest (manifest ("228980", "Steamworks Common Redistributables", "4")) == null);
    assert (SteamLibrary.parse_manifest (manifest ("620; rm -rf ~", "Bad", "4")) == null);
    assert (SteamLibrary.parse_manifest (manifest ("-1", "Bad", "4")) == null);
    assert (SteamLibrary.parse_manifest ("not a manifest") == null);
}

private void test_launchers () {
    var home = new_home ();
    var own = Path.build_filename (home, ".var", "app", SteamLibrary.APP_ID);
    var root = Path.build_filename (own, ".local", "share", "Steam");
    var other = Path.build_filename (home, "otherdrive");
    var applications = Path.build_filename (home, "applications");

    assert (SteamLibrary.find_root (home) == null);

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

    assert (SteamLibrary.find_root (home) == root);
    assert (SteamLibrary.library_dirs (root, home).length == 2);

    var games = SteamLibrary.installed_games (root, home);
    assert (games.size () == 2);
    SteamLibrary.sync_launchers (games, root, home, applications);

    var portal = Path.build_filename (applications, SteamLibrary.DESKTOP_PREFIX + "620.desktop");
    var entry = new KeyFile ();
    try {
        entry.load_from_file (portal, KeyFileFlags.NONE);
        assert (entry.get_string ("Desktop Entry", "Name") == "Portal 2");
        assert (entry.get_string ("Desktop Entry", "Exec") ==
            "flatpak run com.valvesoftware.Steam steam://rungameid/620");
        assert (entry.get_string ("Desktop Entry", "Icon") == icon);
    } catch (Error e) {
        error (e.message);
    }
    assert (SteamLibrary.icon_for (root, home, "70") == SteamLibrary.APP_ID);

    games.remove ("620");
    SteamLibrary.sync_launchers (games, root, home, applications);
    assert (!FileUtils.test (portal, FileTest.EXISTS));
    assert (FileUtils.test (Path.build_filename (applications, SteamLibrary.DESKTOP_PREFIX + "70.desktop"), FileTest.EXISTS));

    games.remove_all ();
    SteamLibrary.sync_launchers (games, null, home, applications);
    assert (!FileUtils.test (Path.build_filename (applications, SteamLibrary.DESKTOP_PREFIX + "70.desktop"), FileTest.EXISTS));
    assert (FileUtils.test (Path.build_filename (applications, "other.desktop"), FileTest.EXISTS));
}

private void test_quiet () {
    var quiet = new GameQuiet ();

    quiet.playing = true;
    quiet.update ();
    assert (quiet.do_not_disturb && quiet.silenced_by_us);
    quiet.playing = false;
    quiet.update ();
    assert (!quiet.do_not_disturb && !quiet.silenced_by_us);

    // Already on before the game: stays on after it
    quiet.user_changed (true);
    quiet.playing = true;
    quiet.update ();
    quiet.playing = false;
    quiet.update ();
    assert (quiet.do_not_disturb);

    // Turned off during the game: a second client must not turn it on again
    quiet.user_changed (false);
    quiet.playing = true;
    quiet.update ();
    quiet.user_changed (false);
    quiet.update ();
    assert (!quiet.do_not_disturb);

    // Switched off in Settings during a game
    quiet = new GameQuiet ();
    quiet.playing = true;
    quiet.update ();
    quiet.enabled = false;
    quiet.update ();
    assert (!quiet.do_not_disturb);

    // The daemon restarted after a game ended while it was down
    quiet = new GameQuiet ();
    quiet.do_not_disturb = true;
    quiet.silenced_by_us = true;
    quiet.update ();
    assert (!quiet.do_not_disturb);
}

private void test_lutris_library () {
    assert (LutrisLibrary.parse_exe ("game:\n  exe: drive_c/A B/Foo Launcher.exe\n  prefix: /x\n")
            == "drive_c/A B/Foo Launcher.exe");
    assert (LutrisLibrary.parse_exe ("game:\n  exe: 'C:\\G\\x.exe'\n") == "C:\\G\\x.exe");
    assert (LutrisLibrary.parse_exe ("script:\n  game:\n    exe: no.exe\n") == null);

    assert (LutrisLibrary.wm_class_for ("drive_c/Battle.net/Battle.net Launcher.exe") == "battle.net.exe");
    assert (LutrisLibrary.wm_class_for ("C:\\Games\\Witcher3.exe") == "witcher3.exe");
    assert (LutrisLibrary.wm_class_for ("drive_c/x/Launcher.exe") == null);
    assert (LutrisLibrary.wm_class_for ("/usr/bin/supertux") == null);

    var home = new_home ();
    var data = LutrisLibrary.data_dir (home);
    var user_data = Path.build_filename (home, ".local", "share");
    var applications = Path.build_filename (user_data, "applications");
    assert (LutrisLibrary.installed_games (home).length == 0);

    put_file (Path.build_filename (data, "games", "bnet-1.yml"), "game:\n  exe: drive_c/Battle.net Launcher.exe\n");
    Sqlite.Database db;
    assert (Sqlite.Database.open (Path.build_filename (data, "pga.db"), out db) == Sqlite.OK);
    assert (db.exec ("CREATE TABLE games (id INTEGER PRIMARY KEY, name TEXT, slug TEXT, runner TEXT, "
                     + "configpath TEXT, installed INTEGER);"
                     + "INSERT INTO games VALUES (1, 'Battle.net', 'battlenet', 'wine', 'bnet-1', 1);"
                     + "INSERT INTO games VALUES (2, 'Removed', 'removed', 'wine', 'x', 0);"
                     + "INSERT INTO games VALUES (3, 'From Steam', 's', 'steam', 'x', 1);") == Sqlite.OK);

    var games = LutrisLibrary.installed_games (home);
    assert (games.length == 1 && games[0].wm_class == "battle.net.exe");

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
    assert ("Exec=flatpak run net.lutris.Lutris lutris:rungameid/1\n" in contents);
    assert ("StartupWMClass=battle.net.exe\n" in contents);
    assert ("PrefersNonDefaultGPU=true\n" in contents);
    assert ("Icon=net.lutris.Lutris\n" in contents);

    LutrisLibrary.sync_launchers (new GLib.GenericArray<LutrisLibrary.Game> (), user_data);
    assert (!FileUtils.test (entry, FileTest.EXISTS));
    // Launchers Lutris made itself stay
    assert (FileUtils.test (own_file, FileTest.EXISTS));
}

private void test_prefer_discrete_gpu () {
    assert (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("flatpak run net.lutris.Lutris lutris:rungameid/1"));
    assert (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("env LUTRIS_SKIP_INIT=1 flatpak run net.lutris.Lutris lutris:rungameid/1"));
    assert (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("/usr/bin/flatpak run --command=/app/bin/steam com.valvesoftware.Steam @@u %U @@"));
    assert (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("steam steam://rungameid/1091500"));
    assert (SettingsDaemon.Utils.GameLaunchers.starts_game_app ("xdg-open steam://rungameid/1091500"));
    assert (!SettingsDaemon.Utils.GameLaunchers.starts_game_app ("flatpak run org.mozilla.firefox %u"));
    assert (!SettingsDaemon.Utils.GameLaunchers.starts_game_app ("gedit com.valvesoftware.Steam"));
    assert (!SettingsDaemon.Utils.GameLaunchers.starts_game_app (""));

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
        assert ("PrefersNonDefaultGPU=true\n" in contents);
        assert ("Name=Foo\n" in contents);
        Posix.Stat info;
        assert (Posix.stat (shortcut, out info) == 0);
        assert ((info.st_mode & 0777) == 0750);
        FileUtils.get_contents (chosen, out contents);
        assert (contents == chosen_text);
        FileUtils.get_contents (other, out contents);
        assert (contents == other_text);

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
    assert (SettingsDaemon.Utils.GpuLaunch.wants_discrete (null, "a", false));
    assert (SettingsDaemon.Utils.GpuLaunch.wants_discrete (choices, "other", false));
    assert (SettingsDaemon.Utils.GpuLaunch.wants_discrete (choices, "b", true));
    assert (!SettingsDaemon.Utils.GpuLaunch.wants_discrete (choices, "a", false));
    assert (SettingsDaemon.Utils.GpuLaunch.wants_discrete (choices, "a", true));

    var gpus = new Variant.parsed (
        "[{'Default': <true>, 'Environment': <['A', '1', 'B', '1']>}, "
        + "{'Default': <false>, 'Environment': <['B', '2', 'C', '2']>}]"
    );
    var environment = SettingsDaemon.Utils.GpuLaunch.environment_for (gpus, true);
    assert (environment.length == 4 && environment[0] == "B" && environment[1] == "2");
    assert (SettingsDaemon.Utils.GpuLaunch.choice_file (gpus, true) == "A\nB=2\nC=2\n");
    assert (SettingsDaemon.Utils.GpuLaunch.choice_file (gpus, false) == "A=1\nB=1\nC\n");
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
