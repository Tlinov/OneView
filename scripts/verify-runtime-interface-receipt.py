#!/usr/bin/env python3

import sys
from pathlib import Path

from runtime_receipt.self_test import self_test
from runtime_receipt.validator import validate


def main() -> None:
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        print("Runtime interface receipt self-test passed")
    elif len(sys.argv) == 4:
        validate(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3])
        print(f"Runtime interface receipt verified: {sys.argv[1]}")
    else:
        raise SystemExit(
            "usage: verify-runtime-interface-receipt.py RECEIPT XCSTRINGS LANGUAGE | --self-test"
        )


if __name__ == "__main__":
    main()
