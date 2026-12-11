#!/bin/bash
# End-to-end check of the TunnelBridge on a private D-Bus session and a headless mutter, so nothing touches the live
# desktop. Needs a built daemon (BUILD, default /tmp/sdbuild), mutter, and two installed Flatpak apps to act as sandboxed callers:
# APP, which the policy allows (default com.oculusdesktop.calculator), and OTHER, which it does not (default
# com.oculusdesktop.camera); any app with python3 and PyGObject works. A fake `aws` stands in for the AWS CLI and the
# Session Manager plugin, and a fake ~/.aws holds two profiles, so no AWS account is needed. Run it in the toolbox.
set -u
BUILD=${BUILD:-/tmp/sdbuild}
APP=${APP:-com.oculusdesktop.calculator}
OTHER=${OTHER:-com.oculusdesktop.camera}
SOCKET=tunnel-e2e-$$
SRC=$(cd "$(dirname "$0")/.." && pwd)
export BUILD APP OTHER SOCKET SRC
exec dbus-run-session -- bash -c '
    unset DISPLAY WAYLAND_DISPLAY
    mutter --headless --wayland --no-x11 --virtual-monitor 1280x800 --wayland-display=$SOCKET >/dev/null 2>&1 &
    mutter_pid=$!
    for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/$SOCKET" ] && break; sleep 0.2; done
    export WAYLAND_DISPLAY=$SOCKET GDK_BACKEND=wayland GTK_A11Y=none NO_AT_BRIDGE=1

    work=$XDG_RUNTIME_DIR/$SOCKET.work; mkdir -p $work/bin
    printf "[Callers]\nApps=$APP;\n" >$work/policy.conf
    printf "[default]\nregion = eu-west-1\n[profile work]\nsso_session = corp\n[profile expired]\n[sso-session corp]\nsso_start_url = https://example.invalid\n" >$work/aws_config
    printf "[ci]\naws_access_key_id = AKIAEXAMPLEEXAMPLE\naws_secret_access_key = very-secret-value\n" >$work/aws_credentials

    # The fake CLI: records what it was asked, fails like an expired SSO login for one profile, and otherwise prints what the
    # Session Manager plugin prints and keeps running (with a child, like the real one) until it is ended
    cat >$work/bin/aws <<FAKE
#!/bin/sh
profile=
prev=
for arg in "\$@"; do
    [ "\$prev" = --profile ] && profile=\$arg
    prev=\$arg
done
if [ "\$profile" = expired ]; then
    echo "The SSO session associated with this profile has expired or is otherwise invalid. To refresh this SSO session run aws sso login with the corresponding profile." >&2
    exit 255
fi
printf "%s\n" "\$@" >$work/argv
echo "\$\$" >$work/aws.pid
echo "Starting session with SessionId: fake-session"
echo "Port 1 opened for sessionId fake-session."
echo "Waiting for connections..."
sleep 300 &
echo "\$!" >$work/sleep.pid
wait
FAKE
    chmod +x $work/bin/aws

    mkdir -p $work/schemas && cp $SRC/data/*.gschema.xml $work/schemas/ && glib-compile-schemas $work/schemas

    # Keep the private bus from starting a second document portal, which would fight the live one over /run/user/UID/doc
    python3 -c "
import sys
from gi.repository import Gio, GLib
Gio.bus_own_name(Gio.BusType.SESSION, \"org.freedesktop.portal.Documents\", Gio.BusNameOwnerFlags.NONE, None, None, None)
GLib.timeout_add_seconds(180, sys.exit)
GLib.MainLoop().run()" &
    stub_pid=$!

    PATH=$work/bin:$PATH OCULUS_TUNNEL_BRIDGE_POLICY=$work/policy.conf AWS_CONFIG_FILE=$work/aws_config \
        AWS_SHARED_CREDENTIALS_FILE=$work/aws_credentials XDG_DATA_HOME=$work/data \
        GSETTINGS_SCHEMA_DIR=$work/schemas GSETTINGS_BACKEND=memory \
        $BUILD/src/com.oculusdesktop.settings-daemon >$work/daemon.log 2>&1 &
    daemon_pid=$!
    for _ in $(seq 50); do
        gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.NameHasOwner com.oculusdesktop.TunnelBridge 2>/dev/null | grep -q true && break
        sleep 0.2
    done

    for app in $APP $OTHER; do mkdir -p $XDG_RUNTIME_DIR/app/$app; done
    shared=$XDG_RUNTIME_DIR/app/$APP
    cat >"$shared/client.py" <<PY
import sys
from gi.repository import Gio, GLib
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
loop = GLib.MainLoop(); got = {}
def on_closed(conn, sender, path, iface, name, params):
    got["closed"] = params.unpack(); loop.quit()
bus.signal_subscribe(None, "com.oculusdesktop.TunnelBridge", "Closed", None, None, 0, on_closed)
def call(method, args, reply):
    return bus.call_sync("com.oculusdesktop.TunnelBridge", "/com/oculusdesktop/TunnelBridge", "com.oculusdesktop.TunnelBridge",
                         method, args, GLib.VariantType(reply), 0, 60000, None)
def open_tunnel(a):
    return call("OpenSsmTunnel", GLib.Variant("(ssssu)", (a[0], a[1], a[2], a[3], int(a[4]))), "((uu))").unpack()[0]
try:
    mode = sys.argv[1]
    if mode == "list":
        print("PROFILES", call("ListAwsProfiles", None, "(as)").unpack()[0])
    elif mode == "open":
        handle, port = open_tunnel(sys.argv[2:7])
        print("OPENED", handle, port)
    elif mode == "open-hold":
        handle, port = open_tunnel(sys.argv[2:7])
        print("OPENED", handle, port, flush=True)
        GLib.timeout_add_seconds(8, loop.quit); loop.run()
    elif mode == "open-close":
        handle, port = open_tunnel(sys.argv[2:7])
        print("OPENED", handle, port)
        call("Close", GLib.Variant("(u)", (handle,)), "()")
        GLib.timeout_add_seconds(20, loop.quit); loop.run()
        print("CLOSED", got.get("closed"))
    elif mode == "close":
        call("Close", GLib.Variant("(u)", (int(sys.argv[2]),)), "()")
        print("CLOSE-OK")
except GLib.Error as e:
    print("ERROR", e.message); sys.exit(3)
PY
    cp "$shared/client.py" $XDG_RUNTIME_DIR/app/$OTHER/client.py
    fail=0
    check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi; }
    as_app() { flatpak run --talk-name=com.oculusdesktop.TunnelBridge --command=python3 $APP "$shared/client.py" "$@" 2>&1; }
    alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
    wait_gone() { for _ in $(seq 40); do alive "$1" || return 0; sleep 0.25; done; return 1; }
    ID=i-0123456789abcdef0

    out=$(gdbus call --session --dest com.oculusdesktop.TunnelBridge --object-path /com/oculusdesktop/TunnelBridge \
        --method com.oculusdesktop.TunnelBridge.ListAwsProfiles 2>&1)
    check "host caller refused" "echo \"\$out\" | grep -qi \"Only Flatpak apps\""

    out=$(flatpak run --command=python3 $APP "$shared/client.py" list 2>&1)
    check "app without the grant cannot reach it" "echo \"\$out\" | grep -q ERROR"

    out=$(flatpak run --talk-name=com.oculusdesktop.TunnelBridge --command=python3 $OTHER $XDG_RUNTIME_DIR/app/$OTHER/client.py list 2>&1)
    check "an app that is not in the policy is refused" "echo \"\$out\" | grep -q \"not allowed\""

    out=$(as_app list)
    check "profiles are listed by name" "echo \"\$out\" | grep -q \"\\[.ci., .default., .expired., .work.\\]\""
    check "no key or secret is returned" "! echo \"\$out\" | grep -q -e AKIA -e very-secret"

    # The caller stays for a few seconds: the tunnel runs while it is there, and is ended when it leaves without closing it
    as_app open-hold work eu-west-1 $ID db.internal.example 5432 >$work/hold.out &
    hold_pid=$!
    for _ in $(seq 100); do grep -q "^OPENED" $work/hold.out && break; sleep 0.2; done
    out=$(cat $work/hold.out)
    check "a tunnel opens" "echo \"\$out\" | grep -q \"^OPENED [0-9]* [0-9]*\""
    port=$(echo "$out" | sed -n "s/^OPENED [0-9]* \([0-9]*\)/\1/p")
    check "the CLI got the instance, document, parameters, profile and region" \
        "[ \"\$(tr \"\n\" \" \" <$work/argv)\" = \"ssm start-session --target $ID --document-name AWS-StartPortForwardingSessionToRemoteHost --parameters {\\\"host\\\":[\\\"db.internal.example\\\"],\\\"portNumber\\\":[\\\"5432\\\"],\\\"localPortNumber\\\":[\\\"$port\\\"]} --profile work --region eu-west-1 \"  ]"
    aws_pid=$(cat $work/aws.pid 2>/dev/null); sleep_pid=$(cat $work/sleep.pid 2>/dev/null)
    check "the CLI is running while the caller is there" "alive \"$aws_pid\" && alive \"$sleep_pid\""
    wait $hold_pid
    check "a caller that goes away takes its tunnel with it" "wait_gone \"$aws_pid\" && wait_gone \"$sleep_pid\""

    rm -f $work/argv $work/aws.pid $work/sleep.pid
    out=$(as_app open-close default "" $ID 10.0.0.5 3306)
    check "close ends the tunnel and Closed comes back" "echo \"\$out\" | grep -q \"CLOSED (.*closed\""
    aws_pid=$(cat $work/aws.pid 2>/dev/null); sleep_pid=$(cat $work/sleep.pid 2>/dev/null)
    check "the CLI and its child are gone after close" "wait_gone \"$aws_pid\" && wait_gone \"$sleep_pid\""
    check "no --region without a region" "! grep -q -e --region $work/argv"

    out=$(as_app close 4242)
    check "a handle the caller does not own is refused" "echo \"\$out\" | grep -q \"no such tunnel\""

    rm -f $work/argv
    out=$(as_app open nosuch "" $ID db 5432)
    check "an unknown profile is refused" "echo \"\$out\" | grep -q \"no AWS profile\""
    out=$(as_app open --debug "" $ID db 5432)
    check "an option as the profile is refused" "echo \"\$out\" | grep -q \"Invalid AWS profile\""
    out=$(as_app open work "us-east-1 --debug" $ID db 5432)
    check "an option in the region is refused" "echo \"\$out\" | grep -q \"Invalid AWS region\""
    out=$(as_app open work "" "--target" db 5432)
    check "a bad instance ID is refused" "echo \"\$out\" | grep -q \"Invalid instance ID\""
    out=$(as_app open work "" $ID "db\"],\"x\":[\"y" 5432)
    check "a host that breaks out of the parameters is refused" "echo \"\$out\" | grep -q \"Invalid database host\""
    out=$(as_app open work "" $ID db 0)
    check "port 0 is refused" "echo \"\$out\" | grep -q \"Invalid database port\""
    check "nothing was started by the refusals" "[ ! -e $work/argv ]"

    out=$(as_app open expired "" $ID db 5432)
    check "the CLI message comes back for an expired login" "echo \"\$out\" | grep -q \"SSO session\""
    check "a failed start leaves nothing running and nothing recorded" "[ ! -e $work/argv ]"

    kill $daemon_pid $mutter_pid $stub_pid 2>/dev/null
    [ -n "$KEEP" ] || rm -rf "$shared/client.py" "$XDG_RUNTIME_DIR/app/$OTHER/client.py" $work
    exit $fail
'
