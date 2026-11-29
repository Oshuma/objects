GODOT ?= godot
USER_DIR ?= $(HOME)/.local/share/godot/app_userdata/Object Explorer
LOG := $(USER_DIR)/logs/godot.log

.DEFAULT_GOAL := help
.PHONY: help run clean

help: ## Show this help
	@awk 'BEGIN {FS = ":.*## "} /^[a-zA-Z_-]+:.*## / {printf "  \033[36m%-8s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# Godot rotates godot.log at startup, so wait for the new file before tailing it.
run: ## Run the project and tail its log
	@marker=$$(mktemp); \
	$(GODOT) --path . >/dev/null 2>&1 & pid=$$!; \
	trap 'kill $$pid 2>/dev/null; rm -f "$$marker"' INT TERM EXIT; \
	for i in $$(seq 50); do [ "$(LOG)" -nt "$$marker" ] && break; sleep 0.1; done; \
	tail -F -n +1 --pid=$$pid "$(LOG)" 2>/dev/null

clean: ## Remove cached responses and settings
	rm -rf "$(USER_DIR)/cache" "$(USER_DIR)/settings.cfg"
