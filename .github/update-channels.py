#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Raise the pinned commits in .guix-channel, and print what changed as Markdown.

Takes the last commit of each channel that is a few days old: by then, the servers
have built most of its packages, and Guix and nonguix fit together.
"""

import re
import subprocess
import sys
import tempfile
import time

FILE = ".guix-channel"
DAYS = {"guix": 3, "nonguix": 3}                # others: the newest commit
CHANNEL = re.compile(
    r'\(name (?P<name>\S+)\)\s*\(url "(?P<url>[^"]+)"\)\s*'
    r'\(branch "(?P<branch>[^"]+)"\)\s*\(commit "(?P<commit>[0-9a-f]{40})"\)')


def git(directory, *arguments):
    return subprocess.run(["git", "-C", directory, *arguments], check=True,
                          stdout=subprocess.PIPE, text=True).stdout.strip()


def fetch(directory, *arguments):
    """Fetch commits without their files, trying again if the server fails."""
    for attempt in range(6):
        try:
            return git(directory, "fetch", "--quiet", "--filter=tree:0", *arguments)
        except subprocess.CalledProcessError:
            if attempt == 5:
                raise
            time.sleep(30 * 2 ** attempt)


def newer_commit(name, url, branch, old):
    """Return the commit to use now, which is OLD if there is no newer one."""
    with tempfile.TemporaryDirectory() as directory:
        git(directory, "init", "--quiet", "--bare")
        fetch(directory, "--depth=1", url, old)
        # Guix gets more than a hundred commits a day.
        fetch(directory, "--depth=3000", url, branch)
        new = git(directory, "rev-list", "-1", "--first-parent",
                  f"--before={DAYS.get(name, 0)} days ago", "FETCH_HEAD")
        dates = [int(git(directory, "show", "-s", "--format=%ct", commit))
                 for commit in (old, new or old)]
        return new if dates[1] > dates[0] else old


def main():
    with open(FILE, encoding="utf-8") as file:
        text = file.read()
    channels = list(CHANNEL.finditer(text))
    if len(channels) != text.count("(name "):
        sys.exit(f"cannot read all channels in {FILE}")
    for channel in channels:
        old = channel["commit"]
        new = newer_commit(channel["name"], channel["url"], channel["branch"], old)
        if new != old:
            text = text.replace(old, new)
            print(f"- **{channel['name']}:** `{old[:7]}` to `{new[:7]}`")
    with open(FILE, "w", encoding="utf-8") as file:
        file.write(text)


main()
