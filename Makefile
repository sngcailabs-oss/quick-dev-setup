# Convenience targets. Nothing here is required: each target is a one-liner
# you can also type. `make` on its own prints this list.

SHELL := /bin/bash
.PHONY: help test test-sh lint parity audit dry-run catalog clean

help:
	@echo "devsetup"
	@echo
	@echo "  make test      run the self-test harness for this platform"
	@echo "  make lint      shellcheck (bash) or a parse check (Windows)"
	@echo "  make parity    both catalogs expose the same capability keys"
	@echo "  make catalog   regenerate docs/catalog.md from the catalog"
	@echo "  make audit     read-only inventory of this machine"
	@echo "  make dry-run   rehearse a standard install, change nothing"
	@echo "  make clean     remove local test artefacts"
	@echo
	@echo "macOS and Linux only; Windows: .\\tools\\selftest.ps1"

ifeq ($(OS),Windows_NT)
test:
	powershell -NoProfile -ExecutionPolicy Bypass -File tools/selftest.ps1
lint:
	powershell -NoProfile -ExecutionPolicy Bypass -Command "$$e=$$null; [void][System.Management.Automation.Language.Parser]::ParseFile('devsetup.ps1',[ref]$$null,[ref]$$e); if ($$e.Count) { $$e; exit 1 } else { 'parse ok' }"
else
test: lint parity
	./tools/selftest.sh
lint:
	for f in devsetup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh; do bash -n "$$f" || exit 1; done
	shellcheck -S warning devsetup.sh devsetup-macos.sh devsetup-linux.sh lib/*.sh tools/*.sh
endif

parity:
	./tools/check-parity.sh

catalog:
	./tools/gen-catalog.sh > docs/catalog.md

audit:
	./devsetup.sh --audit

dry-run:
	./devsetup.sh --dry-run --yes --preset standard

clean:
	rm -rf sandbox pwsh shellcheck-v* *.tar.xz *.tar.gz
