#!/usr/bin/env bash
# Full mode: installs omarkable on the spare A/B system slot. Options: see install-omarchy.sh --help.
exec "$(dirname "$0")/install-omarchy.sh" --full "$@"
