"""Check that the server and renderer in a paired release checkout agree."""
import argparse
import os
import re
import subprocess
import sys
from pathlib import Path


def check(command, directory, environment, summary):
    result = subprocess.run(command, cwd=directory, env=environment, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    print(result.stdout, flush=True)
    result.check_returncode()
    if not re.search(summary, result.stdout, re.MULTILINE):
        sys.exit(f"Missing a passing, nonempty test summary in {directory}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkout", type=Path, nargs="?", default=Path(__file__).resolve().parents[1])
    parent = parser.parse_args().checkout.resolve()
    backend = parent / "autogenesis"
    frontend = parent / "autogenesis_frontend"
    required = [backend / "lib/autogenesis/action_executor.ex",
                frontend / "lib/services/build_channel_service.dart",
                frontend / "lib/renderer/ast_renderer.dart",
                frontend / "lib/ui/platform_intents.dart",
                frontend / "test/contract/join_host_dated.json"]
    for path in required:
        if not path.is_file():
            sys.exit(f"Missing {path}. Check out the complete source tree in {parent}.")

    environment = dict(os.environ, MIX_ENV="test", CONTRACT_WRITE="0", MIMI_BACKEND_ROOT=str(backend))
    check(["mix", "test", "test/autogenesis/capability_parity_test.exs",
           "test/autogenesis_web/contract_fixtures_test.exs"], backend, environment,
          r"^[1-9]\d* tests?, 0 failures\s*$")
    check(["flutter", "test", "--reporter", "expanded", "test/contract_fixtures_test.dart"],
          frontend, environment, r"^\S+ \+[1-9]\d*: All tests passed!\s*$")


if __name__ == "__main__":
    main()
