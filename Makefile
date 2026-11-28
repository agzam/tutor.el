ELPA_DIR = $(CURDIR)/.elpa
SANDBOX_DIR = $(CURDIR)/.sandbox
MELPAZOID ?= $(HOME)/GitHub/riscy/melpazoid/melpazoid/melpazoid.el

# Neither -Q nor --batch relocates user-emacs-directory, so every Emacs here
# takes --init-directory and an eln redirect into .sandbox/.  The redirect is
# guarded twice: a build without native compilation still defines the
# function, but leaves the variable it assigns to unbound.
EMACS_Q = emacs -Q --init-directory "$(SANDBOX_DIR)" \
	--eval "(when (and (featurep 'native-compile) (fboundp 'startup-redirect-eln-cache)) (startup-redirect-eln-cache \"$(SANDBOX_DIR)/eln-cache/\"))" \
	--eval "(setq package-user-dir \"$(ELPA_DIR)\")" \
	--eval "(require 'package)"

EMACS_BATCH = $(EMACS_Q) --batch \
	--eval "(add-to-list 'package-archives '(\"melpa\" . \"https://melpa.org/packages/\"))" \
	--eval "(package-initialize)"

EMACS_SANDBOX = $(EMACS_Q) \
	--eval "(package-initialize)"

.PHONY: help test deps lint checkdoc melpazoid check-autoloads check-compile compile clean sandbox

help:
	@echo "Available commands:"
	@echo "  make deps              Install dependencies"
	@echo "  make sandbox           Launch emacs -Q with tutor loaded"
	@echo "  make lint              Run package-lint"
	@echo "  make checkdoc          Run checkdoc"
	@echo "  make melpazoid         Run melpazoid, the checks a MELPA reviewer runs"
	@echo "  make test              Run unit tests"
	@echo "  make compile           Byte-compile the package"
	@echo "  make check-autoloads   Generate and load autoloads"
	@echo "  make check-compile     Check for clean byte-compilation"
	@echo "  make clean             Remove compiled files"

$(SANDBOX_DIR):
	@mkdir -p $(SANDBOX_DIR)

# order-only: the sandbox's mtime moves with every file Emacs drops in it,
# and would otherwise send the dependencies through a reinstall
$(ELPA_DIR): | $(SANDBOX_DIR)
	@echo "Installing dependencies..."
	$(EMACS_BATCH) \
	--eval "(package-refresh-contents)" \
	--eval "(package-install 'buttercup)" \
	--eval "(package-install 'gptel)" \
	--eval "(package-install 'package-lint)" \
	--eval "(package-install 'pkg-info)"

deps: $(ELPA_DIR)

sandbox: $(ELPA_DIR)
	$(EMACS_SANDBOX) --directory . \
	--eval "(require 'tutor)" \
	--eval "(message \"tutor sandbox: select a text, then M-x tutor\")"

test: $(ELPA_DIR)
	$(EMACS_BATCH) --directory . \
	--eval "(setq buttercup-stack-frame-style 'omit)" \
	-l test/tutor-tests.el \
	--funcall buttercup-run

lint: $(ELPA_DIR)
	@echo "Linting..."
	@# nothing is filtered out of the output: MELPA's own CI does not filter
	@# either, so a locally hidden warning only surfaces during review
	$(EMACS_BATCH) \
	--eval "(add-to-list 'load-path \".\")" \
	--eval "(require 'package-lint)" \
	--eval "(setq package-lint-main-file \"tutor.el\")" \
	-f package-lint-batch-and-exit tutor.el

checkdoc:
	@echo "Checking documentation strings..."
	@out=$$($(EMACS_Q) --batch \
	--eval "(require 'checkdoc)" \
	--eval "(checkdoc-file \"tutor.el\")" 2>&1); \
	if [ -n "$$out" ]; then echo "$$out"; exit 1; else echo "checkdoc: clean"; fi

melpazoid: $(ELPA_DIR)
	@echo "Running melpazoid..."
	@test -f "$(MELPAZOID)" || { \
	echo "no melpazoid at $(MELPAZOID)"; \
	echo "clone https://github.com/riscy/melpazoid, or set MELPAZOID=/path/to/melpazoid.el"; \
	exit 1; }
	@# melpazoid resolves dependencies against (locate-user-emacs-file "elpa"),
	@# which --init-directory points into the sandbox
	@ln -sfn "$(ELPA_DIR)" "$(SANDBOX_DIR)/elpa"
	@# it checks every .el file beside the one it is pointed at, so give it
	@# only the file that ships - not the test suite, not this checkout
	@stage=$$(mktemp -d) && cp tutor.el $$stage/ && \
	out=$$(cd $$stage && PACKAGE_MAIN=tutor.el $(EMACS_BATCH) \
	--load="$(MELPAZOID)" 2>&1); \
	rm -rf $$stage; \
	if [ -n "$$out" ]; then echo "$$out"; exit 1; else echo "melpazoid: clean"; fi

check-autoloads: $(ELPA_DIR)
	@echo "Generating and loading autoloads..."
	rm -f tutor-autoloads.el
	$(EMACS_BATCH) --directory . \
	--eval "(loaddefs-generate \"$(CURDIR)\" (expand-file-name \"tutor-autoloads.el\" \"$(CURDIR)\"))" \
	--eval "(load (expand-file-name \"tutor-autoloads.el\" \"$(CURDIR)\") nil 'nomessage)"

check-compile: $(ELPA_DIR)
	@echo "Checking byte-compilation..."
	$(EMACS_BATCH) \
	--eval "(setq byte-compile-error-on-warn t)" \
	--eval "(add-to-list 'load-path \".\")" \
	--eval "(unless (byte-compile-file \"tutor.el\") (kill-emacs 1))"
	@# a check, not a build: a leftover .elc makes the next `make test' load
	@# stale bytecode instead of the source it is meant to exercise
	@rm -f *.elc

compile: $(ELPA_DIR)
	@echo "Byte-compiling package files..."
	$(EMACS_BATCH) \
	--eval "(add-to-list 'load-path \".\")" \
	--eval "(byte-compile-file \"tutor.el\")"

clean:
	@echo "Cleaning compiled files..."
	rm -f *.elc test/*.elc tutor-autoloads.el
	rm -rf $(ELPA_DIR) $(SANDBOX_DIR)
