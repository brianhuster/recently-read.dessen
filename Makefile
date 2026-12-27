ZIG ?= zig
OUT ?= zig-out/bin
NAME ?= recent

.PHONY: all install clean

all:
	$(ZIG) build

install: all
	@card="$(TO)"; \
	if [ -z "$$card" ]; then \
		matches="$$(findmnt -rn -o TARGET | while IFS= read -r d; do \
			[ -d "$$d/.crosspoint" ] && printf '%s\n' "$$d"; \
		done)"; \
		count=$$(printf '%s' "$$matches" | grep -c . || true); \
		if [ "$$count" -eq 0 ]; then \
			echo "Error: no mounted CrossPoint card found (mount it or pass TO=/path/to/card)" >&2; exit 1; \
		fi; \
		if [ "$$count" -gt 1 ]; then \
			echo "Error: multiple CrossPoint cards found; pass TO=/path/to/card" >&2; exit 1; \
		fi; \
		card="$$matches"; \
	fi; \
	if [ ! -d "$$card" ]; then \
		echo "Error: $$card is not a directory" >&2; exit 1; \
	fi; \
	mkdir -p "$$card/plugins/$(NAME)" && \
	cp "$(OUT)/app.bin" "$(OUT)/manifest.json" "$$card/plugins/$(NAME)/" && \
	echo "Installed to $$card/plugins/$(NAME)/"

clean:
	rm -rf zig-out .zig-cache build
