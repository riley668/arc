# arc — Workspace toolbox
#
# Install:    make install      (symlinks arc into ~/.local/bin)
# Uninstall:  make uninstall
# Deps:       make check        (reports missing external tools)
# Test:       make test         (syntax + smoke tests)
#
# Everything lives in this folder. Nothing external is required at runtime
# beyond the command-line tools listed in `make check` (or by `arc doctor`).

PREFIX      ?= $(HOME)/.local
BINDIR      ?= $(PREFIX)/bin
SRC         := $(CURDIR)
TARGET      := $(BINDIR)/arc
LIBS        := $(wildcard arc-lib/*.sh)

# External tools arc shells out to. This list lives in arc's doctor() only;
# `make check` delegates to it so the two cannot drift apart.

.PHONY: all install uninstall reinstall check test help

all: help

help:
	@echo "arc — Workspace toolbox"
	@echo
	@echo "  make install     symlink $(TARGET) -> $(SRC)/arc"
	@echo "  make uninstall   remove the symlink"
	@echo "  make reinstall   uninstall then install"
	@echo "  make check       report missing external tools"
	@echo "  make test        syntax-check and smoke-test"
	@echo
	@echo "Keep this folder in place after installing: the symlink points at it."

install:
	@mkdir -p "$(BINDIR)"
	@chmod +x "$(SRC)/arc"
	@ln -sfn "$(SRC)/arc" "$(TARGET)"
	@echo "installed: $(TARGET) -> $(SRC)/arc"
	@command -v arc >/dev/null 2>&1 && echo "arc is on PATH" \
		|| echo "warning: $(BINDIR) is not on PATH"

uninstall:
	@if [ -L "$(TARGET)" ]; then rm -f "$(TARGET)"; echo "removed $(TARGET)"; \
	else echo "nothing to remove at $(TARGET)"; fi

reinstall: uninstall install

check:
	@./arc doctor

test:
	@set -e; \
	echo "syntax:"; \
	bash -n arc && echo "  ok  arc"; \
	for f in $(LIBS); do bash -n "$$f" && echo "  ok  $$f"; done; \
	echo "smoke:"; \
	./arc --help >/dev/null && echo "  ok  arc --help"; \
	./arc img --help >/dev/null && echo "  ok  arc img --help"; \
	./arc vid --help >/dev/null && echo "  ok  arc vid --help"; \
	./arc seal --help >/dev/null && echo "  ok  arc seal --help"; \
	./arc shrink --help >/dev/null && echo "  ok  arc shrink --help"; \
	./arc unseal --help >/dev/null && echo "  ok  arc unseal --help"; \
	if ./arc nosuchgroup >/dev/null 2>&1; then echo "  FAIL bad group exit 0"; exit 1; \
	else echo "  ok  bad group rejected"; fi; \
	echo "all tests passed"
