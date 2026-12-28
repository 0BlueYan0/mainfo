#!/usr/bin/env python3
"""Takes names and addresses out of the output of the signing tools.

The log of a public repository can be read by anybody, and the tools print who a signing
certificate belongs to. The key and the IDs are secrets, which GitHub masks by itself.
"""

import re
import sys

IDENTITY = re.compile(
    rb"((?:Apple (?:Development|Distribution)|iPhone (?:Developer|Distribution)): )"
    rb"[^\"\r\n]*?\([A-Z0-9]{10}\)")
# Not the "@2x.png" of a scaled image.
ADDRESS = re.compile(rb"[\w.+-]+@(?!\dx\.)[\w-]+(?:\.[\w-]+)+")


def redact(line):
    return ADDRESS.sub(b"[redacted]", IDENTITY.sub(rb"\1[redacted]", line))


if __name__ == "__main__":
    # Line by line and flushed, so that the log shows where a long build is.
    for line in sys.stdin.buffer:
        sys.stdout.buffer.write(redact(line))
        sys.stdout.buffer.flush()
