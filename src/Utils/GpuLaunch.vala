/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * The graphics card for an app the settings daemon starts itself. The Dock and the Applications menu do the same for
 * what they start; see the app-gpu key of io.elementary.settings-daemon.graphics.
 */
namespace SettingsDaemon.Utils.GpuLaunch {
    /** Tells Steam's and Lutris's startup scripts that the GPU variables they got were chosen for them. */
    public const string CHOSEN_FOR_VARIABLE = "OCULUS_GPU_APP";
    /** The file in the app's configuration folder those scripts read when nothing was chosen for them. */
    public const string CHOICE_FILE = "oculus-gpu.env";

    // Set by tests to point elsewhere
    internal static string? gpu_mode_path = null;

    /** Whether an app that prefers the discrete GPU gets it, given what the user chose for it. */
    public bool wants_discrete (Variant? app_gpu, string app_id, bool on_battery) {
        var entry = app_gpu != null ? app_gpu.lookup_value (app_id, new VariantType ("(ss)")) : null;
        if (entry == null) {
            return true;
        }

        string plugged_in, battery;
        entry.get ("(ss)", out plugged_in, out battery);
        return (on_battery ? battery : plugged_in) != "integrated";
    }

    /** The environment switcheroo-control gives for the discrete or the default GPU, as name and value pairs. */
    public string[] environment_for (Variant gpus, bool discrete) {
        for (size_t i = 0; i < gpus.n_children (); i++) {
            var gpu = gpus.get_child_value (i);
            var is_default = gpu.lookup_value ("Default", VariantType.BOOLEAN);
            var environment = gpu.lookup_value ("Environment", VariantType.STRING_ARRAY);
            if (is_default != null && is_default.get_boolean () != discrete && environment != null) {
                return environment.dup_strv ();
            }
        }

        return {};
    }

    /**
     * The contents of CHOICE_FILE: a NAME=value line for each variable of the chosen GPU, and a bare NAME for each one
     * only another GPU sets, which must not be left over from whoever started the app.
     */
    public string choice_file (Variant gpus, bool discrete) {
        var values = new GLib.HashTable<string, string> (str_hash, str_equal);
        var chosen = environment_for (gpus, discrete);
        for (int i = 0; i + 1 < chosen.length; i += 2) {
            values[chosen[i]] = chosen[i + 1];
        }

        string[] names = {};
        for (size_t i = 0; i < gpus.n_children (); i++) {
            var environment = gpus.get_child_value (i).lookup_value ("Environment", VariantType.STRING_ARRAY);
            if (environment == null) {
                continue;
            }

            var pairs = environment.dup_strv ();
            for (int p = 0; p + 1 < pairs.length; p += 2) {
                if (!(pairs[p] in names)) {
                    names += pairs[p];
                }
            }
        }

        var text = new StringBuilder ();
        foreach (unowned var name in names) {
            unowned var value = values[name];
            text.append (value != null ? "%s=%s\n".printf (name, value) : "%s\n".printf (name));
        }

        return text.str;
    }

    private Variant? system_property (string name, string path, string property) {
        try {
            var bus = Bus.get_sync (BusType.SYSTEM);
            var reply = bus.call_sync (
                name, path, "org.freedesktop.DBus.Properties", "Get",
                new Variant ("(ss)", name, property), new VariantType ("(v)"), DBusCallFlags.NONE, 1000
            );
            return reply.get_child_value (0).get_variant ();
        } catch (Error e) {
            debug ("Can't read %s from %s: %s", property, name, e.message);
            return null;
        }
    }

    /** False when NVIDIA draws everything or no monitor is on the integrated GPU, see /usr/libexec/oculus-gpu-mode. */
    private bool gpu_choice_allowed () {
        try {
            string contents;
            FileUtils.get_contents (gpu_mode_path ?? "/run/oculus/gpu-mode.json", out contents);
            return !contents.contains ("\"gpu_choice\":false");
        } catch (FileError e) {
            return true;
        }
    }

    /** switcheroo-control's GPUs, or null when there is only one to choose from. */
    public Variant? gpus () {
        if (!gpu_choice_allowed ()) {
            return null;
        }

        var gpus = system_property ("net.hadess.SwitcherooControl", "/net/hadess/SwitcherooControl", "GPUs");
        return gpus != null && gpus.n_children () >= 2 ? gpus : null;
    }

    /** Whether an app that prefers the discrete GPU gets it right now. */
    public bool discrete_now (string app_id) {
        Variant? app_gpu = null;
        var source = SettingsSchemaSource.get_default ();
        if (source != null && source.lookup ("io.elementary.settings-daemon.graphics", true) != null) {
            app_gpu = new GLib.Settings ("io.elementary.settings-daemon.graphics").get_value ("app-gpu");
        }

        var battery = system_property ("org.freedesktop.UPower", "/org/freedesktop/UPower", "OnBattery");
        return wants_discrete (app_gpu, app_id, battery != null && battery.get_boolean ());
    }

    /** Put `app_id` on the discrete GPU, unless there is none or the user chose the integrated one for it. */
    public void apply (SubprocessLauncher launcher, string app_id) {
        var list = gpus ();
        if (list == null || !discrete_now (app_id)) {
            return;
        }

        var environment = environment_for (list, true);
        for (int i = 0; i + 1 < environment.length; i += 2) {
            launcher.setenv (environment[i], environment[i + 1], true);
        }
        launcher.setenv (CHOSEN_FOR_VARIABLE, app_id, true);
    }
}
