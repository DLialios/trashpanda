NASM    ?= nasm
CC      ?= cc
BUILD   := build

SRCS    := $(wildcard src/*.asm)
OBJS    := $(patsubst src/%.asm,$(BUILD)/%.o,$(SRCS))
INCS    := $(wildcard src/*.inc)
EMBEDS  := minisign.pub $(wildcard assets/*.png assets/fonts/*.ttf)

GTK     := gtk+-3.0 pangocairo fontconfig
LIBS    := -lcurl -lz -lzstd -llzma -lcrypto -lpthread -lm $(shell pkg-config --libs $(GTK))
CFLAGS  := -g -Wno-deprecated-declarations $(shell pkg-config --cflags $(GTK))

all: trashpanda

trashpanda: $(OBJS)
	$(CC) -pie -o $@ $^ $(LIBS)

$(BUILD)/%.o: src/%.asm $(INCS) $(EMBEDS) | $(BUILD)
	$(NASM) -f elf64 -g -F dwarf -Isrc/ -o $@ $<

$(BUILD):
	mkdir -p $(BUILD)

LIB     := $(BUILD)/libtrashpanda.a
TESTS   := $(patsubst tests/%.c,%,$(wildcard tests/*_test.c))

$(LIB): $(filter-out $(BUILD)/main.o,$(OBJS))
	rm -f $@
	ar rcs $@ $^

$(BUILD)/%_test: tests/%_test.c $(wildcard tests/stub_*.c) $(LIB)
	$(CC) $(CFLAGS) -o $@ $< $(LIB) $(LIBS)

PACKAGE             ?= 2440760.zip
HAVE_PACKAGE        := $(wildcard $(PACKAGE))
ARGS_depot_test     := $(HAVE_PACKAGE)
ARGS_download_test  := leaks
LIVE_base_test      := net
LIVE_depot_test     := $(HAVE_PACKAGE) net
LIVE_update_test    := live
LIVE_model_test     := live
LIVE_TESTS          := base_test $(if $(HAVE_PACKAGE),depot_test) update_test model_test

test: $(addprefix run-,$(TESTS))
test-live: $(addprefix live-,$(LIVE_TESTS))

run-%: $(BUILD)/%
	$(BUILD)/$* $(ARGS_$*)

live-%: $(BUILD)/%
	$(BUILD)/$* $(LIVE_$*)

clean:
	rm -rf $(BUILD) trashpanda

.PHONY: all test test-live clean
.SECONDARY:
