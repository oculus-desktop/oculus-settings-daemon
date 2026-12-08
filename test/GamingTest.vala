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

public static int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/steam/vdf", test_vdf);
    Test.add_func ("/steam/manifest", test_manifest);
    Test.add_func ("/steam/launchers", test_launchers);
    Test.add_func ("/gaming/quiet", test_quiet);
    return Test.run ();
}
