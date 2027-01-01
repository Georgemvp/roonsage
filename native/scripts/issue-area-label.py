#!/usr/bin/env python3
"""Prints the area label for a bug report issue, or nothing.

Reads the issue text from the environment variable ISSUE_BODY (never from a command line) and looks at the
"### Where does it go wrong?" answer of .github/ISSUE_TEMPLATE/bug_report.yml. Used by
.github/workflows/issue-area-label.yml.
"""
import os
import re

AREAS = {
    "AI Studio": "area:ai-studio",
    "Discover": "area:discover",
    "Scheduled": "area:scheduled",
    "Sonic AI": "area:sonic-ai",
    "AI Taste": "area:taste",
    "Your Year": "area:your-year",
    "Enrichment": "area:enrichment",
    "Analyzer": "area:analyzer",
    "Now playing": "area:now-playing",
    "Roon playback": "area:roon-playback",
    "Settings": "area:settings",
    "Onboarding and pairing": "area:onboarding",
    "iOS app": "area:ios",
    "Android app": "area:android",
    "Docker or Linux server": "area:docker",
    "Other": "area:other",
}


def label_for(body: str) -> str:
    match = re.search(r"^###\s+Where does it go wrong\?\s*\n+(.+?)\s*$", body or "", re.M)
    if not match:
        return ""
    return AREAS.get(match.group(1).strip(), "")


if __name__ == "__main__":
    print(label_for(os.environ.get("ISSUE_BODY", "")))
