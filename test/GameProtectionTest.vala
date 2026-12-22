/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon.Utils;

private void test_on_needs_nothing () {
    assert (GameProtection.next_step ("on", false, true) == GameProtection.Step.NOTHING);
    // Even for someone who said never, and someone who can't change it
    assert (GameProtection.next_step ("on", true, false) == GameProtection.Step.NOTHING);
}

private void test_pending_offers_only_the_restart () {
    assert (GameProtection.next_step ("pending-on", false, true) == GameProtection.Step.RESTART);
    assert (GameProtection.next_step ("pending-on", true, true) == GameProtection.Step.RESTART);
}

private void test_off_asks_an_administrator () {
    assert (GameProtection.next_step ("off", false, true) == GameProtection.Step.ASK);
    assert (GameProtection.next_step ("pending-off", false, true) == GameProtection.Step.ASK);
}

private void test_never_is_respected () {
    assert (GameProtection.next_step ("off", true, true) == GameProtection.Step.NEVER);
}

private void test_a_standard_user_is_pointed_to_settings () {
    assert (GameProtection.next_step ("off", false, false) == GameProtection.Step.SETTINGS);
}

private void test_answers () {
    assert (GameProtection.answer (GameProtection.Step.NOTHING, false) == "on");
    assert (GameProtection.answer (GameProtection.Step.NEVER, false) == "never");
    assert (GameProtection.answer (GameProtection.Step.ASK, true) == "started");
    assert (GameProtection.answer (GameProtection.Step.ASK, false) == "later");
    assert (GameProtection.answer (GameProtection.Step.SETTINGS, false) == "later");
}

public int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/game-protection/on", test_on_needs_nothing);
    Test.add_func ("/game-protection/pending", test_pending_offers_only_the_restart);
    Test.add_func ("/game-protection/off", test_off_asks_an_administrator);
    Test.add_func ("/game-protection/never", test_never_is_respected);
    Test.add_func ("/game-protection/standard-user", test_a_standard_user_is_pointed_to_settings);
    Test.add_func ("/game-protection/answers", test_answers);
    return Test.run ();
}
