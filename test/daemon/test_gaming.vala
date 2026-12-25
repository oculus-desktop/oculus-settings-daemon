/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon;

namespace DaemonTests {
    [DBus (name = "com.feralinteractive.GameMode")]
    public class FakeGameMode : Object {
        private int _count = 0;
        public int client_count { get { return _count; } }

        [DBus (visible = false)]
        public void set_count (int count) {
            _count = count;
            bus.changed ("/com/feralinteractive/GameMode", "com.feralinteractive.GameMode", "ClientCount", new Variant.int32 (count));
        }
    }

    private void test_game_notifications () {
        var notifications = new GLib.Settings ("io.elementary.notifications");
        var gaming = new GLib.Settings ("io.elementary.settings-daemon.gaming");
        var game_mode = new FakeGameMode ();
        bus.run (() => bus.connection.register_object ("/com/feralinteractive/GameMode", game_mode));

        var backend = new Backends.GameNotifications ();
        game_mode.set_count (1);
        bus.own ("com.feralinteractive.GameMode");
        wait_until (() => notifications.get_boolean ("do-not-disturb"), "silence while playing");
        assert_true (gaming.get_boolean ("silenced-by-game"));

        game_mode.set_count (0);
        wait_until (() => !notifications.get_boolean ("do-not-disturb"), "sound again");
        assert_false (gaming.get_boolean ("silenced-by-game"));

        // Turning the option off during a game lifts the silence
        game_mode.set_count (2);
        wait_until (() => notifications.get_boolean ("do-not-disturb"), "silence");
        gaming.set_boolean ("silence-notifications", false);
        wait_until (() => !notifications.get_boolean ("do-not-disturb"), "the option to apply");
        gaming.set_boolean ("silence-notifications", true);
        wait_until (() => notifications.get_boolean ("do-not-disturb"), "the option back on");

        // A choice the user makes during a game is kept after it
        notifications.set_boolean ("do-not-disturb", false);
        wait_until (() => !gaming.get_boolean ("silenced-by-game"), "the user's choice");
        notifications.set_boolean ("do-not-disturb", true);
        run_for (100);
        game_mode.set_count (0);
        run_for (300);
        assert_true (notifications.get_boolean ("do-not-disturb"));

        // GameMode exiting counts as the game ending
        notifications.set_boolean ("do-not-disturb", false);
        game_mode.set_count (1);
        wait_until (() => notifications.get_boolean ("do-not-disturb"), "silence");
        bus.release ("com.feralinteractive.GameMode");
        wait_until (() => !notifications.get_boolean ("do-not-disturb"), "GameMode gone");
        backend = null;
    }

    private void test_steam_games () {
        var steam = path_in ("home/.var/app/com.valvesoftware.Steam/.local/share/Steam");
        var launcher = path_in ("data/applications/com.oculusdesktop.steamgame.440.desktop");
        var other = path_in ("data/applications/com.oculusdesktop.steamgame.570.desktop");

        var backend = new Backends.SteamGames ();
        // Steam has not run: the daemon waits for its library
        run_for (3300);
        assert_false (FileUtils.test (launcher, FileTest.EXISTS));

        DirUtils.create_with_parents (path_in ("system-flatpak/app/com.valvesoftware.Steam"), 0755);
        put (Path.build_filename (steam, "steamapps", "appmanifest_440.acf"),
             "\"AppState\" { \"appid\" \"440\" \"name\" \"Team Fortress 2\" \"StateFlags\" \"4\" }");
        wait_until (() => FileUtils.test (launcher, FileTest.EXISTS), "the launcher");
        assert_true ("Exec=flatpak run com.valvesoftware.Steam steam://rungameid/440" in slurp (launcher));

        // The library is watched once found
        put (Path.build_filename (steam, "steamapps", "appmanifest_570.acf"),
             "\"AppState\" { \"appid\" \"570\" \"name\" \"Dota 2\" \"StateFlags\" \"4\" }");
        wait_until (() => FileUtils.test (other, FileTest.EXISTS), "the second launcher");

        var gaming = new GLib.Settings ("io.elementary.settings-daemon.gaming");
        gaming.set_boolean ("games-in-menu", false);
        wait_until (() => !FileUtils.test (launcher, FileTest.EXISTS) && !FileUtils.test (other, FileTest.EXISTS), "removal");
        gaming.reset ("games-in-menu");
        wait_until (() => FileUtils.test (launcher, FileTest.EXISTS), "the launcher back");
        backend = null;
    }

    private void make_library (string path, string sql) {
        DirUtils.create_with_parents (Path.get_dirname (path), 0755);
        Sqlite.Database db;
        assert_cmpint (Sqlite.Database.open (path, out db), CompareOperator.EQ, Sqlite.OK);
        assert_cmpint (db.exec ("CREATE TABLE IF NOT EXISTS games (id INTEGER PRIMARY KEY, name TEXT, slug TEXT, runner TEXT, "
                         + "configpath TEXT, installed INTEGER); " + sql), CompareOperator.EQ, Sqlite.OK);
    }

    private void test_lutris_games () {
        var database = path_in ("home/.var/app/net.lutris.Lutris/data/lutris/pga.db");
        var launcher = path_in ("data/applications/net.lutris.Lutris.game.1.desktop");
        var second = path_in ("data/applications/net.lutris.Lutris.game.2.desktop");
        DirUtils.create_with_parents (path_in ("system-flatpak/app/net.lutris.Lutris"), 0755);
        DirUtils.create_with_parents (path_in ("home/.var/app"), 0755);

        var backend = new Backends.LutrisGames ();
        run_for (3300);
        assert_false (FileUtils.test (launcher, FileTest.EXISTS));

        // Lutris appears, and its directories one level at a time
        make_library (database, "INSERT INTO games VALUES (1, 'Celeste', 'celeste', 'linux', '', 1);");
        wait_until (() => FileUtils.test (launcher, FileTest.EXISTS), "the launcher", 20);
        assert_true ("Name=Celeste" in slurp (launcher));

        // A change in a watched directory is picked up
        make_library (database, "INSERT INTO games VALUES (2, 'Hades', 'hades', 'linux', '', 1);");
        put (path_in ("home/.var/app/net.lutris.Lutris/data/lutris/changed"), "");
        wait_until (() => FileUtils.test (second, FileTest.EXISTS), "the second launcher", 20);

        // A library that cannot be read keeps the launchers that are there
        put (database, "this is not a database, this is not a database, this is not a database");
        run_for (3500);
        assert_true (FileUtils.test (launcher, FileTest.EXISTS));

        var gaming = new GLib.Settings ("io.elementary.settings-daemon.gaming");
        gaming.set_boolean ("games-in-menu", false);
        wait_until (() => !FileUtils.test (launcher, FileTest.EXISTS) && !FileUtils.test (second, FileTest.EXISTS), "removal");
        gaming.reset ("games-in-menu");
        backend = null;
        FileUtils.remove (database);
    }

    private void test_launcher_gpu () {
        var menu = path_in ("data/applications/made-by-lutris.desktop");
        var desktop = path_in ("home/Desktop/game.desktop");
        put (menu, "[Desktop Entry]\nType=Application\nName=A\nExec=lutris lutris:rungameid/1\n");
        put (desktop, "[Desktop Entry]\nType=Application\nName=B\nExec=steam steam://rungameid/2\n", 0755);

        var backend = new Backends.GameLauncherGpu ();
        wait_until (() => "PrefersNonDefaultGPU=true" in slurp (menu) && "PrefersNonDefaultGPU=true" in slurp (desktop),
                    "the preference");
        Posix.Stat info;
        assert_cmpint (Posix.stat (desktop, out info), CompareOperator.EQ, 0);
        assert_cmpint64 ((int64) ((info.st_mode & 0777)), CompareOperator.EQ, 0755);

        var later = path_in ("home/Desktop/later.desktop");
        put (later, "[Desktop Entry]\nType=Application\nName=C\nExec=steam\n");
        wait_until (() => "PrefersNonDefaultGPU=true" in slurp (later), "a new launcher");
        backend = null;
    }

    private void test_game_drives () {
        var notifications = fake_notifications ();
        var app = TestApplication.create ();
        var machine = path_in ("machine");
        var drive = Path.build_filename (machine, "drive");
        var games = Path.build_filename (drive, "Games");
        DirUtils.create_with_parents (games, 0755);
        put (Path.build_filename (machine, "sdb1"), "");
        DirUtils.create_with_parents (Path.build_filename (machine, "by-uuid"), 0755);
        FileUtils.symlink (Path.build_filename (machine, "sdb1"), Path.build_filename (machine, "by-uuid", "ABCD-1234"));
        put (path_in ("mountinfo"), "40 20 8:17 / %s rw shared:1 - ext4 %s rw\n".printf (drive, Path.build_filename (machine, "sdb1")));
        put (path_in ("launchers.conf"), "# comment\nnet.lutris.Lutris\n");
        var overrides = path_in ("data/flatpak/overrides/net.lutris.Lutris");
        put (overrides, "[Context]\nfilesystems=%s;~/keep;\n".printf (games));

        Backends.GameDriveMigration.START_DELAY_SECONDS = 1;
        Backends.GameDriveMigration.MOUNTINFO_PATH = path_in ("mountinfo");
        Backends.GameDriveMigration.LAUNCHERS_PATH = path_in ("launchers.conf");
        Backends.GameDriveMigration.FLAGS_DIR = path_in ("flags");
        Backends.GameDriveMigration.BY_UUID_DIR = Path.build_filename (machine, "by-uuid");
        Backends.GameDriveMigration.folder_root = machine + "/";
        var settings = new GLib.Settings ("io.elementary.settings-daemon.gaming");
        var log = path_in ("pkexec.log");
        fake_program ("pkexec", "echo \"$@\" >> '%s'\nexit \"$(cat '%s')\"".printf (log, path_in ("pkexec.status")));
        put (path_in ("pkexec.status"), "126\n");

        var backend = new Backends.GameDriveMigration (app);
        var TITLE = "Let game launchers use “drive”?";
        wait_until (() => notifications.find (TITLE) != null, "the question");
        var asked = notifications.find (TITLE);
        assert_cmpint64 ((int64) settings.get_int64 ("game-drives-asked"), CompareOperator.GT, 0);
        assert_cmpint (asked.actions.length, CompareOperator.GT, 0);

        // Not asked again the same week
        var again = new Backends.GameDriveMigration (app);
        run_for (1500);
        assert_cmpint64 ((int64) notifications.count (), CompareOperator.EQ, 1);

        // A closed password prompt changes nothing
        app.activate_action ("allow-game-drive", new Variant.string ("ABCD-1234"));
        wait_until (() => slurp (log) != "", "the helper");
        assert_cmpstr (slurp (log), CompareOperator.EQ, "/usr/libexec/oculus-disks-helper games-drive %s on\n".printf (Path.build_filename (machine, "sdb1")));
        run_for (200);
        assert_true (games in slurp (overrides));
        assert_false (asked.closed);

        // An unknown drive is not handed to the helper
        app.activate_action ("allow-game-drive", new Variant.string ("FFFF-0000"));
        run_for (200);
        assert_cmpint (slurp (log).split ("\n").length, CompareOperator.EQ, 2);

        put (path_in ("pkexec.status"), "0\n");
        app.activate_action ("allow-game-drive", new Variant.string ("ABCD-1234"));
        wait_until (() => !(games in slurp (overrides)), "the old folder to be removed");
        assert_true ("~/keep" in slurp (overrides));
        wait_until (() => asked.closed, "the question to be withdrawn");

        // A drive flagged elsewhere (Disks) is cleaned up without asking
        put (overrides, "[Context]\nfilesystems=%s;\n".printf (games));
        put (path_in ("flags/ABCD-1234"), "");
        var third = new Backends.GameDriveMigration (app);
        wait_until (() => !(games in slurp (overrides)), "the clean up");
        assert_cmpint64 ((int64) notifications.count (), CompareOperator.EQ, 1);

        backend = null;
        again = null;
        third = null;
    }

    public void add_gaming_tests () {
        Test.add_func ("/gaming/notifications", test_game_notifications);
        Test.add_func ("/gaming/steam", test_steam_games);
        Test.add_func ("/gaming/lutris", test_lutris_games);
        Test.add_func ("/gaming/launcher-gpu", test_launcher_gpu);
        Test.add_func ("/gaming/drives", test_game_drives);
    }
}
