#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Print a Markdown summary of the current workflow run.

Reads the jobs and artifacts of the run with `gh', the channel commits from
.guix-channel, and from the environment (all optional) VERSIONS, a JSON object
of package versions; LIVE_SHA256 and OFFLINE_SHA256, JSON objects of checksums by
file name; and PROVIDED, the checksum and address of the file that the offline
ISO needs from the user.
"""

import json
import os
import re
import subprocess
from datetime import datetime

REPOSITORY = os.environ["GITHUB_REPOSITORY"]
RUN = os.environ["GITHUB_RUN_ID"]
SITE = f"https://github.com/{REPOSITORY}"
RESULTS = {"success": "✅ Passed", "failure": "❌ Failed",
           "cancelled": "⚪ Cancelled", "skipped": "⚪ Skipped"}
JOBS = {"channels": "Guix and channels", "system": "System",
        "home": "Home environment", "live ISO": "Live and netboot ISO",
        "offline ISO": "Offline ISO"}
ARTIFACTS = {"live-iso": "Regular installer: downloads the system while installing",
             "netboot-iso": "Small installer: loads the live ISO over a wired network",
             "offline-iso": "Installer that needs no network",
             "install-test": "Logs and screenshots of the live and netboot tests",
             "offline-install-test": "Logs and screenshots of the offline test"}
INSTALL_STEP = "Test in virtual machines"


def api(path):
    return json.loads(subprocess.check_output(
        ["gh", "api", f"repos/{REPOSITORY}/{path}"]))


def parse(time):
    return datetime.fromisoformat(time.replace("Z", "+00:00"))


def duration(item):
    if not (item["started_at"] and item["completed_at"]):
        return ""
    seconds = parse(item["completed_at"]) - parse(item["started_at"])
    return f"{max(1, round(seconds.total_seconds() / 60))} min"


def size(count):
    return f"{count / 1e9:.1f} GB" if count >= 1e9 else f"{count / 1e6:.1f} MB"


def table(header, rows):
    lines = [header, ["---"] * len(header), *rows]
    return "\n".join(f"| {' | '.join(line)} |" for line in lines) + "\n"


def results(jobs):
    rows = []
    for job in jobs:
        rows.append([f"[{JOBS[job['name']]}]({job['html_url']})",
                     RESULTS.get(job["conclusion"], "❔ Unknown"), duration(job)])
        for step in job["steps"]:
            if step["name"] == INSTALL_STEP and step["conclusion"] != "skipped":
                rows.append([f"[Install test]({job['html_url']})",
                             RESULTS.get(step["conclusion"], "❔ Unknown"),
                             duration(step)])
    return rows


def downloads(artifacts):
    return [[f"[**{artifact['name']}**]"
             f"({SITE}/actions/runs/{RUN}/artifacts/{artifact['id']})",
             ARTIFACTS.get(artifact["name"], ""),
             size(artifact["size_in_bytes"]),
             f"{parse(artifact['expires_at']):%Y-%m-%d %H:%M} UTC"]
            for artifact in artifacts]


def versions():
    rows = [[name, f"`{version}`"] for name, version
            in json.loads(os.environ.get("VERSIONS") or "{}").items()]
    with open(".guix-channel", encoding="utf-8") as file:
        commits = dict(re.findall(
            r'\(name (\S+)\)[^()]*(?:\([^()]*\)\s*){2}\(commit "([0-9a-f]{40})"\)',
            file.read()))
    guix, nonguix = commits["guix"], commits["nonguix"]
    return rows + [
        ["Guix", f"[`{guix[:7]}`](https://codeberg.org/guix/guix/commit/{guix})"],
        ["nonguix", f"[`{nonguix[:7]}`]"
                    f"(https://gitlab.com/nonguix/nonguix/-/commit/{nonguix})"]]


def main():
    jobs = [job for job in api(f"actions/runs/{RUN}/jobs?per_page=100")["jobs"]
            if job["name"] in JOBS]
    artifacts = api(f"actions/runs/{RUN}/artifacts?per_page=100")["artifacts"]
    commit = os.environ.get("COMMIT") or os.environ["GITHUB_SHA"]

    passed = all(job["conclusion"] == "success" for job in jobs)
    print(f"# {'✅ Build passed' if passed else '❌ Build did not pass'}\n")
    print(f"Commit [`{commit[:7]}`]({SITE}/commit/{commit})\n")

    print("## Downloads\n")
    if artifacts:
        print(table(["File", "Contents", "Size", "Available until"],
                    downloads(artifacts)))
        print("You need to be signed in to GitHub to download these.\n")
    else:
        print("This run saved no files. To get the live ISO, open "
              f"[Build]({SITE}/actions/workflows/build.yml) and choose "
              "**Run workflow**.\n")

    if any(artifact["name"].endswith("-iso") for artifact in artifacts):
        print(f"""### Use an ISO

Find the USB stick (16 GB or more for the offline ISO, 4 GB for the others) with
`lsblk -o NAME,SIZE,MODEL`, and put its name in place of `sdX`. **This erases the
stick.** Replace `live` with `netboot` or `offline` for the other ISOs.

```bash
unzip live-iso.zip
sudo dd if=live.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

Then continue with step 2 of [INSTALL.md]({SITE}/blob/{commit}/INSTALL.md).
""")
        sums = {**json.loads(os.environ.get("LIVE_SHA256") or "{}"),
                **json.loads(os.environ.get("OFFLINE_SHA256") or "{}")}
        if sums:
            print(table(["File", "SHA-256"],
                        [[f"`{name}`", f"`{value}`"]
                         for name, value in sums.items()]))
        if os.environ.get("PROVIDED"):
            checksum, url = os.environ["PROVIDED"].split()
            print("To install the NVIDIA driver from the offline ISO, also put "
                  f"[this file from NVIDIA]({url}) on another USB stick "
                  f"(SHA-256 `{checksum}`).\n")

    print("## Results\n")
    print(table(["Build", "Result", "Time"], results(jobs)))
    print("## Versions\n")
    print(table(["Component", "Version"], versions()))


if __name__ == "__main__":
    main()
