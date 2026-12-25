#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Print a Markdown summary of the current workflow run.

Reads the jobs and artifacts of the run with `gh', the channel commits from
channels.scm, and from the environment (all optional) VERSIONS, a JSON object
of package versions, and ISO_SHA256.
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
        "home": "Home environment", "live ISO": "Live ISO"}
ARTIFACTS = {"live-iso": "Live installer ISO, zipped",
             "install-test": "Logs and screenshots of the install test"}
INSTALL_STEP = "Install in a virtual machine"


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
    with open("channels.scm", encoding="utf-8") as file:
        guix, nonguix = re.findall(r'\(commit "([0-9a-f]{40})"\)', file.read())[:2]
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

    if any(artifact["name"] == "live-iso" for artifact in artifacts):
        print(f"""### Use the live ISO

Find the USB stick (8 GB or more) with `lsblk -o NAME,SIZE,MODEL`, and put its
name in place of `sdX`. **This erases the stick.**

```bash
unzip live-iso.zip
sudo dd if=live.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

Then continue with step 2 of [INSTALL.md]({SITE}/blob/{commit}/INSTALL.md).
""")
        if os.environ.get("ISO_SHA256"):
            print(f"SHA-256 of `live.iso`: `{os.environ['ISO_SHA256']}`\n")

    print("## Results\n")
    print(table(["Build", "Result", "Time"], results(jobs)))
    print("## Versions\n")
    print(table(["Component", "Version"], versions()))


if __name__ == "__main__":
    main()
