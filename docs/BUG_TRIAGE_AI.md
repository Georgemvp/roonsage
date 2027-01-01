# Bug reports and AI-assisted fixing

## For users: how to report a bug

The fastest way is inside RoonSage:

1. Open RoonSage and choose **Report a bug** (bottom of the side menu, or press the command key and K).
2. Say what went wrong and how to make it happen again.
3. Look at the report. RoonSage hides personal paths, tokens, keys and private addresses, but read it before you share it: what you type yourself is not checked.
4. Choose **Copy & open GitHub issue**. The form opens with the fields filled in. You need a GitHub account for that; without one, copy the report or save it as a file and send it to whoever runs your server.

You can also open the form yourself: [new bug report](https://github.com/Georgemvp/roonsage/issues/new?template=bug_report.yml).
For a security problem, do not open a public issue. Use a private advisory as described in [`SECURITY.md`](../SECURITY.md).

## For maintainers: from an issue to the files and the check

The form has the fields `version`, `area`, `platform`, `what`, `steps` and `report`, and a workflow turns the area into a label `area:...`.

1. The `area` answer is a row of the triage map in [`ARCHITECTURE.md`](../ARCHITECTURE.md). That row names the files and the tests.
2. The checks for that part are in [`docs/COMMANDS.md`](COMMANDS.md).
3. Paste the prompt below into your AI tool, followed by the issue.

```text
You maintain RoonSage, the repository you are in.
1. Read ARCHITECTURE.md and AGENTS.md. Find the files and tests for this report in the triage map of ARCHITECTURE.md.
2. Treat the report as a guess. Find the exact file and line that shows the cause before you change anything.
3. Reproduce it with the smallest failing test. The checks are listed in docs/COMMANDS.md.
4. Fix the cause with the smallest change. Do not weaken a test. Keep English and Dutch in step.
5. Add a short plain line under "### Unreleased" in CHANGELOG.md, as docs/COMMANDS.md says.
6. Run the checks for the part you changed (docs/COMMANDS.md) and quote their output.
7. Commit on a branch and do not push until I say so.

REPORT:
<paste the issue here>
```

## Privacy before you share a raw export

- No `/Users/<name>/`, `/home/<name>/` or drive paths.
- No `?token=...`, `Bearer ...` or API keys.
- No listening history, e-mail addresses or your own network addresses.
- The in-app reporter removes the known patterns; what you typed yourself you must read.
