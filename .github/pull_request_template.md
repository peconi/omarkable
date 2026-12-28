## What and why

<!-- What changed? Why does it help? -->

## Related issue

<!-- Link the issue if there is one. -->

## How you tested

<!-- Check what you ran. Paste each command and its last line below. Mention any skips. -->

- [ ] `tools/check-no-vendor-files.sh` ended with `check-no-vendor-files: OK`.
- [ ] `bash tests/host/run.sh` ended with `passed: N, failed: 0`.
- [ ] The tests for my area passed. I checked the expected last lines in AGENTS.md under "Check and test".
- [ ] `shellcheck -S warning <files you changed>` produced no output for the shell files I changed.
- [ ] I tried the change on a tablet or in the simulator.

<!-- Describe what you tried and what happened. For a tablet, include the model, reMarkable OS version and mode. If you used the simulator, say so. If you did not use a tablet, write "not tried on a tablet". -->

## Checklist

- [ ] I included no reMarkable files or code.
- [ ] I checked the code, commits and screenshots for secrets and personal data and removed any I found.
- [ ] I updated the docs affected by this change.
- [ ] I agree that my contribution is licensed under the MIT License.
