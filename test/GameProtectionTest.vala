/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using SettingsDaemon.Utils;

private void test_on_needs_nothing () {
    assert_cmpint (GameProtection.next_step ("on", false, true), CompareOperator.EQ, GameProtection.Step.NOTHING);
    // Even for someone who said never, and someone who can't change it
    assert_cmpint (GameProtection.next_step ("on", true, false), CompareOperator.EQ, GameProtection.Step.NOTHING);
}

private void test_pending_offers_only_the_restart () {
    assert_cmpint (GameProtection.next_step ("pending-on", false, true), CompareOperator.EQ, GameProtection.Step.RESTART);
    assert_cmpint (GameProtection.next_step ("pending-on", true, true), CompareOperator.EQ, GameProtection.Step.RESTART);
}

private void test_off_asks_an_administrator () {
    assert_cmpint (GameProtection.next_step ("off", false, true), CompareOperator.EQ, GameProtection.Step.ASK);
    assert_cmpint (GameProtection.next_step ("pending-off", false, true), CompareOperator.EQ, GameProtection.Step.ASK);
}

private void test_never_is_respected () {
    assert_cmpint (GameProtection.next_step ("off", true, true), CompareOperator.EQ, GameProtection.Step.NEVER);
}

private void test_a_standard_user_is_pointed_to_settings () {
    assert_cmpint (GameProtection.next_step ("off", false, false), CompareOperator.EQ, GameProtection.Step.SETTINGS);
}

private void test_answers () {
    assert_cmpstr (GameProtection.answer (GameProtection.Step.NOTHING, false), CompareOperator.EQ, "on");
    assert_cmpstr (GameProtection.answer (GameProtection.Step.NEVER, false), CompareOperator.EQ, "never");
    assert_cmpstr (GameProtection.answer (GameProtection.Step.ASK, true), CompareOperator.EQ, "started");
    assert_cmpstr (GameProtection.answer (GameProtection.Step.ASK, false), CompareOperator.EQ, "later");
    assert_cmpstr (GameProtection.answer (GameProtection.Step.SETTINGS, false), CompareOperator.EQ, "later");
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
