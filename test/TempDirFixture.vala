/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// A case with a folder of its own, removed afterwards along with what the case did to the environment

/** The running case's folder. */
public string test_dir;

public class TempDirFixture : Object {
    private unowned TestFunc body;
    private string? dir = null;
    private string[] environment;

    private static GenericArray<TempDirFixture> fixtures;

    private TempDirFixture (TestFunc body) {
        this.body = body;
    }

    /** Adds a case with the fixture to a suite. */
    public static void add (TestSuite suite, string name, TestFunc body) {
        if (fixtures == null) {
            fixtures = new GenericArray<TempDirFixture> ();
        }
        var fixture = new TempDirFixture (body);
        fixtures.add (fixture);
        suite.add (new TestCase (name, fixture.set_up, (TestFixtureFunc) fixture.run, fixture.tear_down));
    }

    public void set_up () {
        environment = Environ.get ();
        try {
            dir = DirUtils.make_tmp ("settings-daemon-test-XXXXXX");
        } catch (FileError e) {
            error (e.message);
        }
        test_dir = dir;
    }

    public void run () {
        body ();
    }

    // GLib also calls this when it frees a case that never ran
    public void tear_down () {
        if (dir == null) {
            return;
        }
        try {
            new Subprocess (SubprocessFlags.NONE, "rm", "-rf", dir).wait_check ();
        } catch (Error e) {
            error (e.message);
        }
        dir = null;
        foreach (unowned var name in Environment.list_variables ()) {
            if (Environ.get_variable (environment, name) == null) {
                Environment.unset_variable (name);
            }
        }
        foreach (unowned var entry in environment) {
            var parts = entry.split ("=", 2);
            Environment.set_variable (parts[0], parts[1], true);
        }
    }
}
