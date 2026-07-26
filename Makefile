# This Makefile is a thin wrapper around ./stornyx, provided for those who
# prefer typing `make`. It contains no logic of its own — everything lives in
# the CLI, so the two can never drift out of sync.
#
# `make` is not installed by default on Raspberry Pi OS Lite or minimal
# Armbian images. If it is missing, use ./stornyx directly.

.DEFAULT_GOAL := help
.PHONY: help check up down restart status logs update disks backup shell smbstatus

help check up down restart status logs update disks backup shell smbstatus:
	@./stornyx $@

# Swallow extra arguments so that e.g. `make logs samba` does not error.
%:
	@:
