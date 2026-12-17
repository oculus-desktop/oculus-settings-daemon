#!/usr/bin/env python3
"""A stand-in for the desktop portal's folder chooser, for tools/app-bridge-e2e.sh.

Answers FileChooser.OpenFile with the folder named in $WORK/choice (a cancelled dialog when there is none) and writes the
options it was given to $WORK/portal-options.
"""
import os
import sys

from gi.repository import Gio, GLib

work = os.environ["WORK"]
XML = """<node><interface name="org.freedesktop.portal.FileChooser"><method name="OpenFile">
<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/>
</method></interface></node>"""


def handle(conn, sender, path, iface, method, params, invocation):
    options = params.unpack()[2]
    request = "/org/freedesktop/portal/desktop/request/%s/%s" % (sender[1:].replace(".", "_"), options["handle_token"])
    with open(work + "/portal-options", "w", encoding="utf-8") as out:
        out.write(repr(sorted(options.items())))
    invocation.return_value(GLib.Variant("(o)", (request,)))

    def respond():
        try:
            choice = open(work + "/choice", encoding="utf-8").read().strip()
        except OSError:
            choice = ""
        results = {"uris": GLib.Variant("as", ["file://" + choice])} if choice else {}
        conn.emit_signal(sender, request, "org.freedesktop.portal.Request", "Response",
                         GLib.Variant("(ua{sv})", (0 if choice else 1, results)))
        return False

    GLib.timeout_add(200, respond)


def on_bus(conn, _name):
    conn.register_object("/org/freedesktop/portal/desktop", Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], handle, None, None)


Gio.bus_own_name(Gio.BusType.SESSION, "org.freedesktop.portal.Desktop", Gio.BusNameOwnerFlags.NONE, on_bus, None, None)
GLib.timeout_add_seconds(180, sys.exit)
GLib.MainLoop().run()
