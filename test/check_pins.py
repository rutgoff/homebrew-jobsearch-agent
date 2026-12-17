"""Checks that each installed package has the version that the release pinned.

Run it with the Python of the formula:
"$(brew --prefix rutgoff/jobsearch-agent/jobsearch)/libexec/bin/python" test/check_pins.py "$(brew --cache rutgoff/jobsearch-agent/jobsearch)"
"""

import importlib.metadata
import re
import sys
import zipfile

PIN = re.compile(r"^([A-Za-z0-9._-]+)==([^\s;]+)")


def normalize(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def wrong_pins(pins, installed):
    """Return 1 line for each installed package whose version differs from its pin."""
    return [
        f"{name} {version} (pinned {pins[name]})"
        for name, version in sorted(installed.items())
        if pins.get(name, version) != version
    ]


def main(wheel):
    text = (
        zipfile.ZipFile(wheel).read("job_search_agent/release_constraints.txt").decode()
    )
    pins = {
        normalize(match[1]): match[2]
        for match in map(PIN.match, text.splitlines())
        if match
    }
    installed = {
        normalize(dist.metadata["Name"]): dist.version
        for dist in importlib.metadata.distributions()
    }
    wrong = wrong_pins(pins, installed)
    for line in wrong:
        print(line)
    print(f"{len(pins)} pins, {len(wrong)} wrong")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
