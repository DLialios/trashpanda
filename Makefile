export LC_ALL := C

order    = $(shell ls $(1) 2>/dev/null | awk -F/ '{ print $$NF, $$0 }' | sort | cut -d' ' -f2)
LINUX   := $(call order,src/shared/*/*.hex src/linux/*/*.hex)
WINDOWS := $(call order,src/shared/*/*.hex src/windows/[456]*/*.hex)
WINTAIL := $(call order,src/windows/[78]*/*.hex)
ASSETS  := assets/fonts/NotoSans-Regular.ttf assets/fonts/NotoSans-SemiBold.ttf \
           assets/icon.png assets/mark.png minisign.pub

all: trashpanda trashpanda.exe

trashpanda: $(LINUX) $(ASSETS)
	cat $(LINUX) | xxd -r -p | cat - $(ASSETS) > $@
	chmod +x $@

trashpanda.exe: $(WINDOWS) $(WINTAIL) $(ASSETS)
	(cat $(WINDOWS) | xxd -r -p; cat $(ASSETS); cat $(WINTAIL) | xxd -r -p) > $@

check:
	sh layout.sh

clean:
	rm -f trashpanda trashpanda.exe

.PHONY: all check clean
