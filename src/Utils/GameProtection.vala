/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Easy Anti-Cheat games need kernel settings that cost the user hibernation and unsigned drivers (System Settings >
 * Security & Privacy > Game Protection). A game launcher that starts without them asks the settings daemon, through the
 * app bridge, to offer them. This is only the decision of what to do, so that it can be tested.
 */
namespace SettingsDaemon.Utils.GameProtection {
    public enum Step {
        /** Already on: nothing to say */
        NOTHING,
        /** The user said never */
        NEVER,
        /** It is on after a restart: offer only the restart */
        RESTART,
        /** Offer to turn it on and restart */
        ASK,
        /** Needs an administrator, which this account is not: point to the page instead of asking for a password */
        SETTINGS
    }

    /**
     * @param state What oculus-game-protection status says: on, off, pending-on or pending-off
     */
    public Step next_step (string state, bool never, bool administrator) {
        if (state == "on") {
            return Step.NOTHING;
        }

        if (state == "pending-on") {
            return Step.RESTART;
        }

        // Off, or about to be off: nothing is running, and it can be turned on
        if (never) {
            return Step.NEVER;
        }

        return administrator ? Step.ASK : Step.SETTINGS;
    }

    /** What the launcher is told. */
    public string answer (Step step, bool started) {
        switch (step) {
            case Step.NOTHING:
                return "on";
            case Step.NEVER:
                return "never";
            default:
                return started ? "started" : "later";
        }
    }
}
