"""Tests for scripts/testflight-release.py, run against a scripted App Store Connect.

    python3 -m unittest discover scripts/tests
"""

import contextlib
import importlib.util
import io
import os
from pathlib import Path
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "testflight-release.py"
spec = importlib.util.spec_from_file_location("testflight_release", SCRIPT)
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)

APP, GROUP, BUILD = "app-1", "group-1", "build-1"


class ScriptedApple:
    """Answers the requests the script makes, from a few settings a test changes."""

    def __init__(self, *, has_all_builds=None, group_gets_build_after=None, refuse_with=None, listed=True):
        self.has_all_builds = has_all_builds
        # The number of membership checks answered "no" before the group has the build.
        self.group_gets_build_after = group_gets_build_after
        self.refuse_with = refuse_with
        self.listed = listed
        self.membership_checks = 0
        self.posts = []

    def request(self, path, *, query=None, data=None):
        if data is not None:
            self.posts.append(path)
            if self.refuse_with:
                raise release.ApiError(self.refuse_with, "POST", path)
            self.group_gets_build_after = self.membership_checks
            return {}
        if path == "/apps":
            return {"data": [{"id": APP}]}
        if path == "/betaGroups" and "filter[builds]" in query:
            self.membership_checks += 1
            after = self.group_gets_build_after
            has = after is not None and self.membership_checks > after
            return {"data": [{"id": GROUP}] if has else []}
        if path == "/betaGroups":
            attributes = {"name": "Penlift Internal", "isInternalGroup": True}
            if self.has_all_builds is not None:
                attributes["hasAccessToAllBuilds"] = self.has_all_builds
            return {"data": [{"id": GROUP, "attributes": attributes}]}
        if path == f"/betaGroups/{GROUP}/betaTesters":
            return {"data": [{"id": "tester-1"}]}
        if path == "/builds":
            build = {"id": BUILD, "attributes": {"processingState": "VALID", "buildAudienceType": "INTERNAL_ONLY"}}
            return {"data": [build] if self.listed else []}
        if path == f"/builds/{BUILD}/buildBetaDetail":
            return {"data": {"attributes": {"internalBuildState": "READY_FOR_BETA_TESTING"}}}
        raise AssertionError(f"unexpected request {path}")


class Clock:
    """Time that only moves when the script sleeps."""

    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


def deliver(apple, *, automatic=False):
    clock = Clock()
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        release.distribute(apple, APP, GROUP, "20", automatic=automatic, sleep=clock.sleep, clock=clock)
    return output.getvalue()


class DeliveryTests(unittest.TestCase):
    def test_a_build_the_group_already_has_is_not_added_again(self):
        apple = ScriptedApple(group_gets_build_after=0)
        self.assertIn("is available", deliver(apple))
        self.assertEqual(apple.posts, [])

    def test_a_group_that_takes_builds_by_hand_is_given_the_build(self):
        apple = ScriptedApple()
        self.assertIn("is available", deliver(apple))
        self.assertEqual(len(apple.posts), 1)

    def test_a_group_that_gets_every_build_is_waited_for_and_never_asked(self):
        apple = ScriptedApple(group_gets_build_after=3)
        self.assertIn("is available", deliver(apple, automatic=True))
        self.assertEqual(apple.posts, [])

    def test_a_refusal_from_apple_is_followed_by_waiting_for_the_build_to_arrive(self):
        # Build 20: the group gets builds on its own, a moment after the build is ready.
        apple = ScriptedApple(group_gets_build_after=2, refuse_with=422)
        self.assertIn("is available", deliver(apple))
        self.assertEqual(len(apple.posts), 1)

    def test_a_refusal_is_named_when_the_build_never_arrives(self):
        apple = ScriptedApple(refuse_with=422)
        with self.assertRaises(RuntimeError) as failure:
            deliver(apple)
        self.assertIn("422", str(failure.exception))
        self.assertIn("30 minutes", str(failure.exception))
        self.assertEqual(len(apple.posts), 1)

    def test_any_other_error_from_apple_still_stops_the_release(self):
        apple = ScriptedApple(refuse_with=403)
        with self.assertRaises(release.ApiError) as failure:
            deliver(apple)
        self.assertEqual(failure.exception.code, 403)


class DestinationTests(unittest.TestCase):
    def setUp(self):
        os.environ["TESTFLIGHT_GROUP_NAME"] = "Penlift Internal"

    def test_it_says_when_the_group_gets_every_build(self):
        self.assertEqual(release.destination(ScriptedApple(has_all_builds=True)), (APP, GROUP, True))
        self.assertEqual(release.destination(ScriptedApple(has_all_builds=False)), (APP, GROUP, False))

    def test_a_group_that_does_not_say_is_treated_as_taking_builds_by_hand(self):
        self.assertEqual(release.destination(ScriptedApple()), (APP, GROUP, False))


class StatusTests(unittest.TestCase):
    def test_status_says_whether_the_group_has_the_build(self):
        self.assertIn("the internal group has it", release.status(ScriptedApple(group_gets_build_after=0), APP, GROUP, "20"))
        self.assertIn("the internal group does not have it", release.status(ScriptedApple(), APP, GROUP, "20"))

    def test_status_says_when_apple_does_not_list_the_build(self):
        self.assertIn("did not list build 20", release.status(ScriptedApple(listed=False), APP, GROUP, "20"))


if __name__ == "__main__":
    unittest.main()
