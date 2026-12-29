// orbylis-keep-file
/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The per-user carry-over of the renamed app IDs: files in a temporary folder, settings in memory, and a stand-in for
 * the portal's permission store on a private bus */

using SettingsDaemon.Utils;

[DBus (name = "org.freedesktop.impl.portal.PermissionStore")]
class FakeStore : Object {
    /* table "background", id "background": app -> permissions */
    public HashTable<string, GenericArray<string>> apps = new HashTable<string, GenericArray<string>> (str_hash, str_equal);

    public string[] list (string table) throws DBusError, IOError {
        if (table != "background") {
            throw new IOError.NOT_FOUND ("no such table");
        }

        return { "background" };
    }

    public void lookup (
        string table, string id, out HashTable<string, Variant> permissions, out Variant data
    ) throws DBusError, IOError {
        permissions = new HashTable<string, Variant> (str_hash, str_equal);
        foreach (unowned var app in apps.get_keys ()) {
            permissions[app] = new Variant.strv (apps[app].data);
        }
        data = new Variant.byte (0);
    }

    public void set_permission (
        string table, bool create, string id, string app, string[] permissions
    ) throws DBusError, IOError {
        var list = new GenericArray<string> ();
        foreach (unowned var permission in permissions) {
            list.add (permission);
        }
        apps[app] = list;
    }

    public void delete_permission (string table, string id, string app) throws DBusError, IOError {
        apps.remove (app);
    }
}

void test_mimeapps () {
    try {
        var root = DirUtils.make_tmp ("id-migration-XXXXXX");
        var list = Path.build_filename (root, "mimeapps.list");
        var real = Path.build_filename (root, "kept-elsewhere");
        FileUtils.set_contents (real, "[Default Applications]\nx-scheme-handler/settings=com.oculusdesktop.settings.desktop;\n" +
                                      "text/plain=com.oculusdesktop.code.desktop;\n");
        assert_true (FileUtils.symlink (real, list) == 0);

        IdMigration.mimeapps (root, Path.build_filename (root, "no-data-dir"));

        string text;
        FileUtils.get_contents (real, out text);
        assert_cmpstr (text, CompareOperator.EQ, "[Default Applications]\nx-scheme-handler/settings=org.orbylis.settings.desktop;\n" +
                                                 "text/plain=com.oculusdesktop.code.desktop;\n");
        assert_true (FileUtils.test (list, FileTest.IS_SYMLINK));

        FileUtils.unlink (list);
        FileUtils.unlink (real);
        DirUtils.remove (root);
    } catch (Error e) {
        assert_no_error (e);
    }
}

void test_notifications () {
    var schema = SettingsSchemaSource.get_default ().lookup ("io.elementary.notifications.applications", true);
    var path = "/io/elementary/notifications/applications/%s/";
    var old = new Settings.full (schema, null, path.printf ("com.oculusdesktop.settings"));
    var current = new Settings.full (schema, null, path.printf ("org.orbylis.settings"));
    old.set_boolean ("bubbles", false);
    old.set_boolean ("sounds", false);
    current.set_boolean ("sounds", true);

    IdMigration.notifications ();

    assert_false (current.get_boolean ("bubbles"));
    /* A choice already made under the new ID stays */
    assert_true (current.get_boolean ("sounds"));
    assert_null (old.get_user_value ("bubbles"));
    assert_null (old.get_user_value ("sounds"));
}

void test_permissions () {
    var bus = new TestDBus (TestDBusFlags.NONE);
    bus.up ();
    try {
        var service = new DBusConnection.for_address_sync (bus.get_bus_address (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        var client = new DBusConnection.for_address_sync (bus.get_bus_address (),
            DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION);
        var store = new FakeStore ();
        store.apps["com.oculusdesktop.wingpanel"] = new GenericArray<string> ();
        store.apps["com.oculusdesktop.wingpanel"].add ("yes");
        service.register_object ("/org/freedesktop/impl/portal/PermissionStore", store);
        service.call_sync ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                           new Variant ("(su)", "org.freedesktop.impl.portal.PermissionStore", 0), null,
                           DBusCallFlags.NONE, -1);

        var loop = new MainLoop ();
        IdMigration.permissions.begin (client, (object, result) => {
            IdMigration.permissions.end (result);
            loop.quit ();
        });
        loop.run ();

        assert_false ("com.oculusdesktop.wingpanel" in store.apps);
        assert_cmpstr (store.apps["org.orbylis.panel"][0], CompareOperator.EQ, "yes");
        client.close_sync ();
        service.close_sync ();
    } catch (Error e) {
        assert_no_error (e);
    }
    bus.down ();
}

void test_commands () {
    var behavior = new Settings ("io.elementary.desktop.wm.behavior");
    behavior.set_string ("overlay-action", "com.oculusdesktop.wingpanel --toggle-indicator=app-launcher");
    behavior.set_string ("panel-main-menu-action", "my-launcher --of com.oculusdesktop.wingpanel ");

    IdMigration.commands ();

    assert_cmpstr (behavior.get_string ("overlay-action"), CompareOperator.EQ,
                   "org.orbylis.panel --toggle-indicator=app-launcher");
    assert_cmpstr (behavior.get_string ("panel-main-menu-action"), CompareOperator.EQ,
                   "my-launcher --of com.oculusdesktop.wingpanel ");
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/id-migration/mimeapps", test_mimeapps);
    Test.add_func ("/id-migration/notifications", test_notifications);
    Test.add_func ("/id-migration/commands", test_commands);
    Test.add_func ("/id-migration/permissions", test_permissions);
    return Test.run ();
}
