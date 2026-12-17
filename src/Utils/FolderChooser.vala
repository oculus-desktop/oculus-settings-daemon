/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Asks the user for a folder through the desktop portal's file chooser, from the daemon (which is not sandboxed), so the
 * path is a real path on the host. Used by the app bridge's AddGamesFolder: the sandboxed app never names the folder,
 * the user's choice in this dialog is what allows it.
 */
namespace SettingsDaemon.Utils.FolderChooser {
    private const string PORTAL_NAME = "org.freedesktop.portal.Desktop";
    private const string PORTAL_PATH = "/org/freedesktop/portal/desktop";
    private const uint TIMEOUT_SECONDS = 600;
    private uint token_counter = 0;

    /** The request object path the portal uses for a call with this token, made by the same rule as the portal. */
    public string request_path (string unique_name, string token) {
        return "/org/freedesktop/portal/desktop/request/%s/%s".printf (
            unique_name.substring (1).replace (".", "_"), token
        );
    }

    /** The folder out of a portal response's results, or null when there is none (or it is not a local folder). */
    public string? path_from_results (Variant results) {
        var uris = results.lookup_value ("uris", new VariantType ("as"));
        if (uris == null || uris.n_children () != 1) {
            return null;
        }

        try {
            return Filename.from_uri (uris.get_child_value (0).get_string ());
        } catch (ConvertError e) {
            return null;
        }
    }

    /**
     * @return the folder the user chose, or null when they cancelled
     */
    public async string? choose (DBusConnection connection, string title) throws Error {
        var token = "oculus_folder_%u".printf (++token_counter);
        var path = request_path (connection.get_unique_name (), token);

        string? chosen = null;
        bool done = false;
        // Whichever comes first, the answer or the timeout, wakes this function once
        SourceFunc finish = () => {
            if (!done) {
                done = true;
                Idle.add (() => {
                    choose.callback ();
                    return Source.REMOVE;
                });
            }

            return Source.REMOVE;
        };

        // Subscribe first, so a quick answer is not missed
        var subscription = connection.signal_subscribe (
            PORTAL_NAME, "org.freedesktop.portal.Request", "Response", path, null, DBusSignalFlags.NONE,
            (conn, sender, object_path, interface_name, signal_name, parameters) => {
                uint response;
                Variant results;
                parameters.get ("(u@a{sv})", out response, out results);
                chosen = response == 0 ? path_from_results (results) : null;
                finish ();
            }
        );

        var timeout = Timeout.add_seconds (TIMEOUT_SECONDS, () => {
            finish ();
            return Source.REMOVE;
        });

        try {
            var options = new VariantBuilder (new VariantType ("a{sv}"));
            options.add ("{sv}", "handle_token", new Variant.string (token));
            options.add ("{sv}", "directory", new Variant.boolean (true));
            options.add ("{sv}", "modal", new Variant.boolean (true));
            yield connection.call (
                PORTAL_NAME, PORTAL_PATH, "org.freedesktop.portal.FileChooser", "OpenFile",
                new Variant ("(ssa{sv})", "", title, options), new VariantType ("(o)"),
                DBusCallFlags.NONE, -1
            );

            if (!done) {
                yield;
            }
        } finally {
            Source.remove (timeout);
            connection.signal_unsubscribe (subscription);
        }

        return chosen;
    }
}
