#!/usr/bin/env python3
"""Verify the private TestFlight destination and release a processed Penlift build."""

import base64
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils


BUNDLE_ID = "ae.one52.penlift"
API = "https://api.appstoreconnect.apple.com/v1"


def required_variable(name):
    value = os.environ.get(name, "").strip()
    if not value:
        raise ValueError(f"Configure {name} in the penlift-testflight GitHub environment.")
    return value


def base64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


class AppStoreConnect:
    def __init__(self):
        self.key_id = required_variable("APP_STORE_CONNECT_KEY_ID")
        self.issuer = required_variable("APP_STORE_CONNECT_ISSUER_ID")
        key = required_variable("APP_STORE_CONNECT_PRIVATE_KEY")
        try:
            self.key = serialization.load_pem_private_key(key.encode(), password=None)
        except (TypeError, ValueError):
            raise ValueError("The App Store Connect secret must contain the original .p8 key text.") from None
        if not isinstance(self.key, ec.EllipticCurvePrivateKey) or not isinstance(self.key.curve, ec.SECP256R1):
            raise ValueError("The App Store Connect key must use the P-256 curve.")

    def token(self):
        now = int(time.time())
        header = {"alg": "ES256", "kid": self.key_id, "typ": "JWT"}
        claims = {"iss": self.issuer, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
        data = ".".join(base64url(json.dumps(part).encode()) for part in (header, claims))
        r, s = utils.decode_dss_signature(self.key.sign(data.encode(), ec.ECDSA(hashes.SHA256())))
        return data + "." + base64url(r.to_bytes(32, "big") + s.to_bytes(32, "big"))

    def request(self, path, *, query=None, data=None):
        url = API + path
        if query:
            url += "?" + urllib.parse.urlencode(query)
        request = urllib.request.Request(
            url,
            data=json.dumps(data).encode() if data is not None else None,
            headers={"Authorization": "Bearer " + self.token(), "Content-Type": "application/json"},
        )
        try:
            # Apple endpoints should not redirect. Keep the bearer token on this API host.
            with urllib.request.build_opener(NoRedirect).open(request, timeout=30) as response:
                raw = response.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as error:
            raise ApiError(error.code, request.get_method(), path) from None


class ApiError(RuntimeError):
    """An HTTP error from App Store Connect, with its status code."""

    def __init__(self, code, method, path):
        super().__init__(f"App Store Connect returned HTTP {code} for {method} {path}.")
        self.code = code


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def destination(api):
    group_name = required_variable("TESTFLIGHT_GROUP_NAME")
    apps = api.request("/apps", query={"filter[bundleId]": BUNDLE_ID})["data"]
    if len(apps) != 1:
        raise ValueError(f"The API key could not find one App Store Connect app for {BUNDLE_ID}.")
    app_id = apps[0]["id"]
    groups = api.request("/betaGroups", query={"filter[app]": app_id, "filter[name]": group_name})["data"]
    matching = [group for group in groups if group["attributes"]["name"] == group_name
                and group["attributes"]["isInternalGroup"]]
    if len(matching) != 1:
        raise ValueError("Set TESTFLIGHT_GROUP_NAME to the private internal group for Penlift in App Store Connect.")
    group_id = matching[0]["id"]
    testers = api.request(f"/betaGroups/{group_id}/betaTesters", query={"limit": 1})["data"]
    if not testers:
        raise ValueError("The private internal TestFlight group has no testers yet.")
    # A group with access to all builds receives each one by itself and refuses a manual add.
    return app_id, group_id, matching[0]["attributes"].get("hasAccessToAllBuilds") is True


def find_build(api, app_id, number):
    builds = api.request("/builds", query={"filter[app]": app_id, "filter[version]": number})["data"]
    if len(builds) > 1:
        raise ValueError(f"Apple returned multiple builds numbered {number}. Use a new build number.")
    return builds[0] if builds else None


def group_has_build(api, group_id, build_id):
    groups = api.request("/betaGroups", query={"filter[id]": group_id, "filter[builds]": build_id})["data"]
    return any(group["id"] == group_id for group in groups)


def distribute(api, app_id, group_id, number, *, automatic=False, sleep=time.sleep, clock=time.monotonic):
    deadline = clock() + 30 * 60
    print(f"Waiting for Apple to process Penlift build {number}.", flush=True)
    # Nothing is added by hand to a group that receives every build.
    assigned = automatic
    refusal = None
    while clock() < deadline:
        build = find_build(api, app_id, number)
        if build:
            attributes = build["attributes"]
            state = attributes["processingState"]
            if state in {"FAILED", "INVALID"}:
                raise RuntimeError(f"Apple marked build {number} {state}. See the build in App Store Connect.")
            if state == "VALID":
                if attributes.get("buildAudienceType") != "INTERNAL_ONLY":
                    raise RuntimeError("Apple did not identify this as an internal-only build.")
                build_id = build["id"]
                detail = api.request(f"/builds/{build_id}/buildBetaDetail")["data"]["attributes"]
                beta_state = detail["internalBuildState"]
                if beta_state == "MISSING_EXPORT_COMPLIANCE":
                    raise RuntimeError("Apple requires export-compliance information for this build in App Store Connect.")
                if beta_state in {"READY_FOR_BETA_TESTING", "IN_BETA_TESTING"}:
                    if group_has_build(api, group_id, build_id):
                        print(f"Penlift build {number} is available to the configured internal TestFlight group.")
                        return
                    if not assigned:
                        assigned = True
                        try:
                            api.request(f"/builds/{build_id}/relationships/betaGroups",
                                        data={"data": [{"type": "betaGroups", "id": group_id}]})
                        except ApiError as error:
                            # Apple answers 422 when the group receives builds by itself and this
                            # one has not arrived yet. Keep waiting for it to arrive.
                            if error.code != 422:
                                raise
                            refusal = error
        sleep(20)
    message = f"Apple has not confirmed TestFlight availability for build {number} within 30 minutes."
    if refusal:
        message += f" Adding it to the group was refused: {refusal}"
    raise RuntimeError(message)


def status(api, app_id, group_id, number):
    build = find_build(api, app_id, number)
    if not build:
        return f"Apple did not list build {number}."
    state = build["attributes"]["processingState"]
    has = group_has_build(api, group_id, build["id"])
    return (f"Apple has build {number} with processing state {state}; "
            f"the internal group {'has it' if has else 'does not have it'}.")


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in {"preflight", "distribute", "status"}:
        raise ValueError("Usage: testflight-release.py preflight|distribute|status")
    number = required_variable("PENLIFT_TESTFLIGHT_BUILD_NUMBER")
    api = AppStoreConnect()
    app_id, group_id, automatic = destination(api)
    if sys.argv[1] == "status":
        print(f"::notice title=Penlift build status::{status(api, app_id, group_id, number)}")
    elif sys.argv[1] == "preflight":
        if find_build(api, app_id, number):
            raise ValueError(f"Apple already has Penlift build {number}. Use a new release tag with an unused build number.")
        print(f"Verified the Penlift app record, internal group and unused build number {number}.")
    else:
        distribute(api, app_id, group_id, number, automatic=automatic)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError) as error:
        message = str(error).replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
        sys.exit(f"::error title=Penlift TestFlight API::{message}")
