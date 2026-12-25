"""Create a synthetic account with the previous macOS app's native bridge."""

import ctypes as c
import json
import os
from pathlib import Path
import sys


def main():
    library = Path(os.environ["HUGINN_PREVIOUS_LIBRARY"]).resolve(strict=True)
    root = Path(sys.argv[1]).resolve()
    root.mkdir(mode=0o700, exist_ok=False)
    config_path = root / "config"
    config_path.write_text(
        "[reticulum]\n  share_instance = No\n  enable_transport = No\n"
        "[interfaces]\n  [[Test]]\n    type = TCPClientInterface\n"
        "    enabled = Yes\n    target_host = 127.0.0.1\n    target_port = 1\n"
    )
    lib = c.CDLL(str(library))
    create = lib.messenger_create_with_config
    create.argtypes = [c.c_char_p, c.c_char_p]
    create.restype = c.c_long
    destroy = lib.messenger_destroy
    destroy.argtypes = [c.c_long]
    destroy.restype = None
    free = lib.messenger_free_string
    free.argtypes = [c.c_void_p]
    free.restype = None

    def request(method, *args):
        method.restype = c.c_void_p
        output = method(c.c_long(handle), *args)
        if not output:
            raise RuntimeError("empty response from the old framework")
        try:
            return json.loads(c.string_at(output))
        finally:
            free(output)

    config = {
        "username": "rust-upgrade-example",
        "muninn": "rns://" + "cd" * 16,
        "chunk_ttl": "1w",
        "rns_config": str(config_path),
    }
    handle = create(json.dumps(config).encode(), os.fsencode(root / "huginn.db"))
    if handle <= 0:
        raise RuntimeError("cannot create temporary account")
    try:
        uid = request(lib.messenger_create_group, b"upgrade group")["uid"]
        response = request(lib.messenger_send_message, uid.encode(), "История Flutter".encode(), 0)
        if response.get("status") != "ok":
            raise RuntimeError("could not write group history")
        image = Path(__file__).resolve().parents[1] / "crates/mobile/resources/raven.png"
        response = request(lib.messenger_send_file, b"__saved_messages__", b"", os.fsencode(image), 0)
        if response.get("status") != "ok":
            raise RuntimeError("could not save image")
    finally:
        destroy(handle)


if __name__ == "__main__":
    main()
