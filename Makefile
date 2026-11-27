# Builds trashpanda, the x86-64 assembly translation, for Linux.
#
#   make            the program, ./trashpanda
#   make test       build and run every tests/*_test.c, without the network
#   make test-live  the tests that ask Steam's servers, the mirror and GitHub
#   make clean
#
# The assembler runs from here, the top of the repository: the sources embed
# minisign.pub and what is in assets/ by those paths.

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

# The tests are C programs that call the assembly. Each is linked against a
# library of everything but main, and so takes only the modules it uses: a
# test that brings a stand-in for a module (tests/stub_*.c) gets its own.
LIB     := $(BUILD)/libtrashpanda.a
TESTS   := $(patsubst tests/%.c,%,$(wildcard tests/*_test.c))

$(LIB): $(filter-out $(BUILD)/main.o,$(OBJS))
	rm -f $@
	ar rcs $@ $^

$(BUILD)/%_test: tests/%_test.c $(wildcard tests/stub_*.c) $(LIB)
	$(CC) $(CFLAGS) -o $@ $< $(LIB) $(LIBS)

# What each test is run with: the package to read, and words that turn on
# its slower checks. Under test-live, the word that sends it to the network.
#
# A real package holds depot keys, so the repository carries none: the
# checks on one run only if PACKAGE is there.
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
