/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Apart from Application so that the tests can build the application without this entry point
public static int main (string[] args) {
    return new SettingsDaemon.Application ().run (args);
}
