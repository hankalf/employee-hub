#!/usr/bin/env bash
# Sets up the Employee Hub on a Linux desktop.   sudo bash install.sh   (--help for options)
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/linux/install.sh" "$@"
