#!/bin/bash
# End-to-end check of the AppBridge on a private D-Bus session and a headless mutter, so nothing touches the live
# desktop. Needs a built daemon (BUILD, default /tmp/sdbuild), mutter, and an installed Flatpak app to act as the
# sandboxed caller (APP, default com.oculusdesktop.calculator; any app with python3 and PyGObject works).
# A fake Flatpak installation and a stub `flatpak` stand in for the real ones. Run it in the toolbox.
set -u
BUILD=${BUILD:-/tmp/sdbuild}
APP=${APP:-com.oculusdesktop.calculator}
SOCKET=bridge-e2e-$$
SRC=$(cd "$(dirname "$0")/.." && pwd)
export BUILD APP SOCKET SRC
exec dbus-run-session -- bash -c '
    unset DISPLAY WAYLAND_DISPLAY
    mutter --headless --wayland --no-x11 --virtual-monitor 1280x800 --wayland-display=$SOCKET >/dev/null 2>&1 &
    mutter_pid=$!
    for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/$SOCKET" ] && break; sleep 0.2; done
    export WAYLAND_DISPLAY=$SOCKET GDK_BACKEND=wayland GTK_A11Y=none NO_AT_BRIDGE=1

    work=$XDG_RUNTIME_DIR/$SOCKET.work; export WORK=$work; mkdir -p $work/bin $work/sys/exports/share/applications
    for id in org.example.Game org.example.Editor; do mkdir -p $work/sys/app/$id/x86_64/stable; done
    printf "[Desktop Entry]\nName=Example Game\nCategories=Game;\n" >$work/sys/exports/share/applications/org.example.Game.desktop
    printf "[Desktop Entry]\nName=Example Editor\nCategories=Utility;\n" >$work/sys/exports/share/applications/org.example.Editor.desktop
    printf "[Callers]\nApps=$APP;\n[Launchers]\nApps=\n[GamesFolders]\nApps=$APP;\n" >$work/policy.conf
    mkdir -p $work/drive/Games $work/outside
    printf "#!/bin/sh\nprintf \"%%s\\\\n\" \"\$@\" >$work/argv\nexit 5\n" >$work/bin/flatpak; chmod +x $work/bin/flatpak

    mkdir -p $work/schemas && cp $SRC/data/*.gschema.xml $work/schemas/ && glib-compile-schemas $work/schemas

    # Keep the private bus from starting a second document portal, which would fight the live one over /run/user/UID/doc
    python3 -c "
import sys
from gi.repository import Gio, GLib
Gio.bus_own_name(Gio.BusType.SESSION, \"org.freedesktop.portal.Documents\", Gio.BusNameOwnerFlags.NONE, None, None, None)
GLib.timeout_add_seconds(120, sys.exit)
GLib.MainLoop().run()" &
    stub_pid=$!

    # A stand-in for the desktop portal folder chooser (see fake-folder-portal.py)
    python3 $SRC/tools/fake-folder-portal.py >$work/portal.log 2>&1 &
    portal_pid=$!

    OCULUS_GAMES_FOLDER_ROOTS=$work/drive PATH=$work/bin:$PATH FLATPAK_SYSTEM_DIR=$work/sys XDG_DATA_HOME=$work/data OCULUS_APP_BRIDGE_POLICY=$work/policy.conf \
        GSETTINGS_SCHEMA_DIR=$work/schemas GSETTINGS_BACKEND=memory \
        $BUILD/src/com.oculusdesktop.settings-daemon >$work/daemon.log 2>&1 &
    daemon_pid=$!
    for _ in $(seq 50); do
        gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.NameHasOwner com.oculusdesktop.AppBridge 2>/dev/null | grep -q true && break
        sleep 0.2
    done

    shared=$XDG_RUNTIME_DIR/app/$APP; mkdir -p "$shared"
    cat >"$shared/client.py" <<PY
import sys
from gi.repository import Gio, GLib
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
loop = GLib.MainLoop(); got = {}
def on_exited(conn, sender, path, iface, name, params):
    got["sig"] = params.unpack(); loop.quit()
bus.signal_subscribe(None, "com.oculusdesktop.AppBridge", "Exited", None, None, 0, on_exited)
def call(method, args, reply):
    return bus.call_sync("com.oculusdesktop.AppBridge", "/com/oculusdesktop/AppBridge", "com.oculusdesktop.AppBridge",
                         method, args, GLib.VariantType(reply), 0, 5000, None)
try:
    if sys.argv[1] == "folder":
        print("FOLDER", repr(call("AddGamesFolder", None, "(s)").unpack()[0]))
    elif sys.argv[1] == "restart":
        call("RestartApp", GLib.Variant("(as)", (sys.argv[2:],)), "()")
        print("RESTARTING")
    elif sys.argv[1] == "list":
        print("APPS", sorted(a[0] for a in call("ListApps", None, "(a(sssss))").unpack()[0]))
    else:
        sel = {k: GLib.Variant("s", v) for k, v in (x.split("=", 1) for x in sys.argv[3].split(",") if x)}
        call("Run", GLib.Variant("(sa{sv}as)", (sys.argv[2], sel, sys.argv[4:])), "(u)")
        GLib.timeout_add_seconds(20, loop.quit); loop.run()
        print("EXITED", got.get("sig"))
except GLib.Error as e:
    print("ERROR", e.message); sys.exit(3)
PY
    fail=0
    check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi; }
    as_app() { flatpak run --talk-name=com.oculusdesktop.AppBridge --command=python3 $APP "$shared/client.py" "$@" 2>&1; }

    out=$(gdbus call --session --dest com.oculusdesktop.AppBridge --object-path /com/oculusdesktop/AppBridge \
        --method com.oculusdesktop.AppBridge.ListApps 2>&1)
    check "host caller refused" "echo \"\$out\" | grep -qi \"Only Flatpak apps\""

    out=$(flatpak run --command=python3 $APP "$shared/client.py" list 2>&1)
    check "app without the grant cannot reach it" "echo \"\$out\" | grep -q ERROR"

    out=$(as_app list)
    check "list shows the game, not the editor" "echo \"\$out\" | grep -q org.example.Game && ! echo \"\$out\" | grep -q Editor"

    out=$(as_app run org.example.Game "arch=x86_64,branch=stable" --filesystem=host)
    check "game starts and its exit status comes back" "echo \"\$out\" | grep -q \"EXITED (.*, 5)\""
    check "flatpak ran with the selection, caller words after the app ID" \
        "[ \"\$(tr \"\n\" \" \" <$work/argv)\" = \"run --arch=x86_64 --branch=stable org.example.Game --filesystem=host \" ]"

    rm -f $work/argv
    out=$(as_app run org.example.Game "command=sh")
    check "--command is refused" "echo \"\$out\" | grep -q \"Not allowed: command\""
    out=$(as_app run org.example.Game "filesystem=host")
    check "--filesystem is refused" "echo \"\$out\" | grep -q \"Not allowed: filesystem\""
    out=$(as_app run org.example.Game "branch=--env=X=1")
    check "an option hidden in the branch is refused" "echo \"\$out\" | grep -q \"Invalid branch\""
    out=$(as_app run org.example.Editor "")
    check "a non-game app is refused" "echo \"\$out\" | grep -q \"cannot be started\""
    check "nothing was started by the refusals" "[ ! -e $work/argv ]"

    # --- games folders: the user picks in the portal dialog, the app names no path
    overrides=$work/data/flatpak/overrides/$APP
    echo "$work/drive/Games" >$work/choice
    out=$(as_app folder)
    check "a folder on the drive is allowed and named back" "echo \"\$out\" | grep -q \"FOLDER .*drive/Games\""
    check "the override is written for the caller, as a plain filesystems entry" \
        "grep -q \"^filesystems=.*drive/Games;\" $overrides"
    check "the dialog asked for a directory" "grep -q \"directory.*True\" $work/portal-options"
    out=$(as_app folder); n=$(grep -o "drive/Games" $overrides | wc -l)
    check "asking again does not repeat the entry" "[ \"\$n\" = 1 ]"

    for bad in "$work/outside" "$work/drive" "/usr" "$HOME"; do
        echo "$bad" >$work/choice; before=$(cat $overrides)
        out=$(as_app folder)
        check "refused: $bad" "echo \"\$out\" | grep -q ERROR && [ \"\$(cat $overrides)\" = \"\$before\" ]"
    done
    rm -f $work/choice; before=$(cat $overrides)
    out=$(as_app folder)
    check "cancelling gives nothing and writes nothing" "echo \"\$out\" | grep -q \"FOLDER ''\" && [ \"\$(cat $overrides)\" = \"\$before\" ]"

    out=$(flatpak run --command=python3 $APP "$shared/client.py" folder 2>&1)
    check "without the bus grant the app cannot ask" "echo \"\$out\" | grep -q ERROR"

    out=$(as_app restart --filesystem=host)
    check "RestartApp refuses an option" "echo \"\$out\" | grep -q \"Arguments must be text\""
    check "...and starts nothing" "[ ! -e $work/argv ]"
    out=$(as_app restart lutris:install/example)
    for _ in $(seq 40); do [ -e $work/argv ] && break; sleep 0.25; done
    check "RestartApp starts the calling app again, once it has quit, with its words after the app ID" \
        "[ \"\$(tr \"\n\" \" \" <$work/argv)\" = \"run $APP lutris:install/example \" ]"

    kill $daemon_pid $mutter_pid $stub_pid $portal_pid 2>/dev/null
    [ -n "$KEEP" ] || rm -rf "$shared/client.py" $work
    exit $fail
'
