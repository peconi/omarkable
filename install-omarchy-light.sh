#!/usr/bin/env bash
# Light mode: installs omarkable beside the stock reMarkable software. Options: see install-omarchy.sh --help.
exec "$(dirname "$0")/install-omarchy.sh" --light "$@"
