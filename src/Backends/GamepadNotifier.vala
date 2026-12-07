/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

[DBus (name = "org.freedesktop.UPower")]
private interface SettingsDaemon.Backends.UPowerManager : GLib.Object {
    public abstract GLib.ObjectPath[] enumerate_devices () throws GLib.Error;
    public signal void device_added (GLib.ObjectPath device);
    public signal void device_removed (GLib.ObjectPath device);
}

[DBus (name = "org.freedesktop.UPower.Device")]
private interface SettingsDaemon.Backends.UPowerDevice : GLib.Object {
    [DBus (name = "Type")]
    public abstract uint32 device_type { owned get; }
    public abstract string model { owned get; }
    public abstract uint32 battery_level { owned get; }
    public abstract uint32 warning_level { owned get; }
}

/**
 * Tells the person when a game controller connects and when its battery runs low. Controllers show up in
 * UPower as "gaming input" devices (type 12). Controllers that are already connected when the session
 * starts are not announced, but still get a low battery warning.
 */
public class SettingsDaemon.Backends.GamepadNotifier : GLib.Object {
    private const uint32 TYPE_GAMING_INPUT = 12;
    // UPower BatteryLevel: 3 = low, 4 = critical. WarningLevel: 3 = low, 4 = critical, 5 = action.
    private const uint32 LEVEL_LOW = 3;

    private unowned GLib.Application application;
    private UPowerManager? upower = null;
    private GLib.HashTable<string, UPowerDevice> devices;

    public GamepadNotifier (GLib.Application application) {
        this.application = application;
        devices = new GLib.HashTable<string, UPowerDevice> (str_hash, str_equal);
        start.begin ();
    }

    private async void start () {
        try {
            upower = yield GLib.Bus.get_proxy<UPowerManager> (SYSTEM, "org.freedesktop.UPower", "/org/freedesktop/UPower");
            foreach (var path in upower.enumerate_devices ()) {
                yield add_device (path, false);
            }

            upower.device_added.connect ((path) => add_device.begin (path, true));
            upower.device_removed.connect (remove_device);
        } catch (GLib.Error e) {
            debug ("Cannot watch game controllers: %s", e.message);
        }
    }

    private async void add_device (string path, bool announce) {
        try {
            UPowerDevice device = yield GLib.Bus.get_proxy<UPowerDevice> (SYSTEM, "org.freedesktop.UPower", path);
            if (device.device_type != TYPE_GAMING_INPUT || devices.contains (path)) {
                return;
            }

            devices[path] = device;
            ((GLib.DBusProxy) device).g_properties_changed.connect (() => check_battery (path));

            if (announce) {
                var notification = new GLib.Notification (_("Controller connected"));
                notification.set_body (device.model);
                notification.set_icon (new GLib.ThemedIcon ("input-gaming"));
                notification.set_default_action ("app.show-gamepad");
                application.send_notification (notification_id ("connected", path), notification);
            }

            check_battery (path);
        } catch (GLib.Error e) {
            debug ("Cannot read device %s: %s", path, e.message);
        }
    }

    private void remove_device (string path) {
        if (devices.remove (path)) {
            application.withdraw_notification (notification_id ("connected", path));
            application.withdraw_notification (notification_id ("battery", path));
        }
    }

    private void check_battery (string path) {
        var device = devices[path];
        if (device == null) {
            return;
        }

        var id = notification_id ("battery", path);
        if (device.battery_level == LEVEL_LOW || device.battery_level == LEVEL_LOW + 1 || device.warning_level >= LEVEL_LOW) {
            var notification = new GLib.Notification (_("Controller battery is low"));
            notification.set_body (_("%s needs charging soon.").printf (device.model));
            notification.set_icon (new GLib.ThemedIcon ("battery-low"));
            notification.set_default_action ("app.show-gamepad");
            application.send_notification (id, notification);
        } else {
            application.withdraw_notification (id);
        }
    }

    private string notification_id (string kind, string path) {
        return "gamepad.%s.%s".printf (kind, path.replace ("/", "-"));
    }
}
