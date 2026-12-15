"""Disposable second account for the local macOS RNS integration test."""

import ctypes
import json
import os
import sys
import time


def main():
    core = ctypes.CDLL(os.environ["HUGINN_LIBRARY_PATH"])
    core.messenger_create_with_config.restype = ctypes.c_long
    config = {
        "username": "fixture-source",
        "muninn": sys.argv[1],
        "rns_config": os.path.abspath("config"),
        "chunk_ttl": "1w",
    }
    handle = ctypes.c_long(
        core.messenger_create_with_config(json.dumps(config).encode(), b"source.db")
    )
    if handle.value <= 0:
        raise RuntimeError("Could not start the source account")

    def call(name, *args):
        fn = getattr(core, "messenger_" + name)
        fn.restype = ctypes.c_void_p
        ptr = fn(handle, *args)
        if not ptr:
            return {}
        try:
            return json.loads(ctypes.string_at(ptr) or b"{}")
        finally:
            core.messenger_free_string(ctypes.c_void_p(ptr))

    try:
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            event = call("get_event", ctypes.c_int(200))
            if (
                event.get("type") == "muninn_connection"
                and event["data"]["state"] == "connected"
            ):
                break
        else:
            raise RuntimeError("The source account did not connect")
        if "error" in call("create_group", b"Source account group"):
            raise RuntimeError("Could not create the fixture group")
        # A private pipe to the test process. No key in logs, files or argv.
        signature = call("generate_relogin_signature")["signature"]
        print("TRANSFER:" + signature, flush=True)
        sys.stdin.readline()
    finally:
        core.messenger_destroy(handle)


if __name__ == "__main__":
    main()
