CC         = clang
ARCHS      = -arch arm64 -arch x86_64
CFLAGS     = $(ARCHS) -dynamiclib -fobjc-arc -O3 -DNDEBUG -Wall -mmacosx-version-min=14.0
FRAMEWORKS = -framework Foundation -framework QuartzCore -framework Metal -framework AppKit -framework IOKit
SRCS       = src/uncapped.m src/Stretch43.m src/FrameLog.m

all: build/uncapped.dylib build/Uncapped

build/Uncapped: app/Launcher.m
	@mkdir -p build
	$(CC) $(ARCHS) -fobjc-arc -O2 -DNDEBUG -Wall -mmacosx-version-min=14.0 -framework AppKit -o $@ $<
	strip -x $@

build/uncapped.dylib: $(SRCS) src/Stretch43.h src/FrameLog.h
	@mkdir -p build
	$(CC) $(CFLAGS) $(FRAMEWORKS) -o $@ $(SRCS)
	strip -x $@
	codesign -f -s - $@

clean:
	rm -rf build

.PHONY: all clean

STRETCH_TESTS = child root raw top keep
.PHONY: test-stretch $(STRETCH_TESTS:%=test-stretch-%)
test-stretch: $(STRETCH_TESTS:%=test-stretch-%)
$(STRETCH_TESTS:%=test-stretch-%): test-stretch-%: build/Stretch43Test
	@rm -rf build/home-$* && mkdir -p build/home-$*
	CFFIXED_USER_HOME="$(CURDIR)/build/home-$*" DYLD_INSERT_LIBRARIES=build/Stretch43Test.dylib ./build/Stretch43Test $*

TESTFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter -O2 -mmacosx-version-min=14.0 $(FRAMEWORKS)
build/Stretch43Test: tests/Stretch43Test.m src/Stretch43.m src/Stretch43.h
	@mkdir -p build
	$(CC) $(TESTFLAGS) -dynamiclib -install_name "$(CURDIR)/build/Stretch43Test.dylib" -o build/Stretch43Test.dylib src/Stretch43.m
	$(CC) $(TESTFLAGS) -framework MetalKit -o $@ tests/Stretch43Test.m build/Stretch43Test.dylib
