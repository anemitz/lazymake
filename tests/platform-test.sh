#!/bin/sh

set -eu

ROOT=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
MAKE=${MAKE:-make}
HELLO_HEADER=$ROOT/examples/main_deliverable/app/Hello.h
FIXTURE=

cleanup()
{
    if [ -f "$HELLO_HEADER.orig" ]; then
        mv "$HELLO_HEADER.orig" "$HELLO_HEADER"
    fi
    "$MAKE" -C "$ROOT" -f Makefile.inc distclean >/dev/null
    if [ -n "$FIXTURE" ] && [ -d "$FIXTURE" ]; then
        rm -rf "$FIXTURE"
    fi
}

pass()
{
    printf 'ok - %s\n' "$1"
}

fail()
{
    printf 'not ok - %s\n' "$1" >&2
    exit 1
}

assert_equal()
{
    actual=$1
    expected=$2
    label=$3

    if [ "$actual" = "$expected" ]; then
        pass "$label"
    else
        printf 'expected: %s\nactual:   %s\n' "$expected" "$actual" >&2
        fail "$label"
    fi
}

assert_contains()
{
    value=$1
    expected=$2
    label=$3

    case $value in
        *"$expected"*) pass "$label" ;;
        *) fail "$label (missing $expected in $value)" ;;
    esac
}

assert_not_contains()
{
    value=$1
    unexpected=$2
    label=$3

    case $value in
        *"$unexpected"*) fail "$label (found $unexpected in $value)" ;;
        *) pass "$label" ;;
    esac
}

# Print a Make expression after the component Makefile has been included.
expand_call()
{
    component=$1
    expr=$2
    shift 2

    printf '%s\n' \
        '.PHONY: _lazymake_test_value' \
        '_lazymake_test_value:' \
        "	@printf '%s\\n' '$expr'" |
        "$MAKE" -C "$component" --no-print-directory \
            -f Makefile -f - "$@" _lazymake_test_value
}

config_value()
{
    component=$1
    key=$2
    shift 2

    expand_call "$component" "\$($key)" "$@"
}

expect_make_error()
{
    component=$1
    expected=$2
    label=$3
    err=$component.err

    if "$MAKE" -C "$component" package >"$component.out" 2>"$err"; then
        fail "$label"
    fi
    assert_contains "$(cat "$err")" "$expected" "$label"
}

trap cleanup EXIT HUP INT TERM
cleanup

printf 'Testing native %s/%s\n' "$(uname -s)" "$(uname -m)"

"$MAKE" -C "$ROOT/examples/main_deliverable"
"$MAKE" -C "$ROOT/examples/shared_lib"
"$MAKE" -C "$ROOT/examples/mixed_sources"
test_output=$("$MAKE" -C "$ROOT/examples/test_suite" check)
printf '%s\n' "$test_output"
group_check=$("$MAKE" -C "$ROOT/examples/target_groups" check)
printf '%s\n' "$group_check"

package=$(config_value "$ROOT/examples/main_deliverable/app" PKGDIR)
build_root=$(config_value "$ROOT/examples/main_deliverable/app" BUILD_ROOT)
hello_build=$(config_value "$ROOT/examples/main_deliverable/app" BUILDDIR)

[ -x "$package/bin/hello" ] || fail 'binary is packaged'
pass 'binary is packaged'
[ -f "$package/lib/libecho.so" ] || fail 'shared library is packaged'
pass 'shared library is packaged'
[ -x "$package/bin/mixed" ] || fail 'mixed-source binary is packaged'
pass 'mixed-source binary is packaged'
assert_equal "$("$package/bin/hello")" 'hello from lazymake' 'packaged binary runs'
assert_equal "$("$package/bin/mixed")" 'hello from mixed sources' 'mixed binary runs'
assert_contains "$test_output" 'test suite passed' 'check runs declared tests'
assert_contains "$group_check" 'target groups passed' 'grouped tests link their static library'

component_checks=$("$MAKE" -C "$ROOT/examples/component_groups" -j4 check-hello check-mixed)
assert_contains "$component_checks" 'hello passed' 'check-hello verifies the hello binary'
assert_contains "$component_checks" 'mixed passed' 'check-mixed verifies the mixed binary'

group_package=$(config_value "$ROOT/examples/target_groups" PKGDIR)
[ -x "$group_package/bin/app" ] || fail 'grouped binary is packaged'
pass 'grouped binary is packaged'
[ -x "$group_package/bin/extra" ] || fail 'ungrouped binary is packaged'
pass 'ungrouped binary is packaged'
"$group_package/bin/app" || fail 'grouped binary links the static library'
pass 'grouped binary links the static library'
"$group_package/bin/extra" || fail 'ungrouped binary runs without the static library'
pass 'ungrouped binary runs without the static library'

group_dryrun=$("$MAKE" -C "$ROOT/examples/target_groups" -n -B)
app_link=$(printf '%s\n' "$group_dryrun" | awk '/\/bin\/app/{print; exit}')
extra_link=$(printf '%s\n' "$group_dryrun" | awk '/\/bin\/extra/{print; exit}')
assert_contains "$app_link" 'libcore.a' 'group archives reach selected binaries'
assert_not_contains "$extra_link" 'libcore.a' 'group archives skip unrelated binaries'

sleep 1
touch "$ROOT/examples/target_groups/libcore.cc"
group_rebuild=$("$MAKE" -C "$ROOT/examples/target_groups")
assert_contains "$group_rebuild" '/bin/app' 'archive changes relink grouped binaries'
assert_not_contains "$group_rebuild" '/bin/extra' 'archive changes do not relink unrelated binaries'

"$MAKE" -C "$ROOT/examples/external_staticlibs"
ext_package=$(config_value "$ROOT/examples/external_staticlibs/app" PKGDIR)
[ -x "$ext_package/bin/extapp" ] || fail 'external consumer binary is packaged'
pass 'external consumer binary is packaged'
[ -f "$ext_package/lib/libext.a" ] || fail 'external producer archive is packaged'
pass 'external producer archive is packaged'
"$ext_package/bin/extapp" || fail 'external consumer links the producer archive'
pass 'external consumer links the producer archive'

lib_dryrun=$("$MAKE" -C "$ROOT/examples/external_staticlibs/lib" -n -B)
assert_not_contains "$lib_dryrun" 'lazymake-external-' 'archive owner does not emit a refresh proxy'

app_dryrun=$("$MAKE" -C "$ROOT/examples/external_staticlibs/app" -n)
assert_contains "$app_dryrun" 'external_staticlibs/lib' 'consumer refresh proxy recurses into the owner directory'

rm -f "$ext_package/lib/libext.a" "$ext_package/bin/extapp"
"$MAKE" -C "$ROOT/examples/external_staticlibs/app"
[ -f "$ext_package/lib/libext.a" ] || fail 'standalone consumer rebuilds a missing external archive'
pass 'standalone consumer rebuilds a missing external archive'
"$ext_package/bin/extapp" || fail 'standalone consumer links the rebuilt archive'
pass 'standalone consumer links the rebuilt archive'

sleep 1
touch "$ROOT/examples/external_staticlibs/lib/libext.cc"
ext_rebuild=$("$MAKE" -C "$ROOT/examples/external_staticlibs/app")
assert_contains "$ext_rebuild" 'libext.cc' 'consumer refresh rebuilds a stale producer source'
assert_contains "$ext_rebuild" '/bin/extapp' 'consumer refresh relinks after the producer archive changes'

ext_norebuild=$("$MAKE" -C "$ROOT/examples/external_staticlibs/app")
assert_contains "$ext_norebuild" 'external_staticlibs/lib' 'unchanged external refresh still consults the owner'
assert_not_contains "$ext_norebuild" '/bin/extapp' 'unchanged external archive does not relink the consumer'

smoke_build=$(config_value "$ROOT/examples/test_suite" BUILDDIR)
[ -x "$smoke_build/tests/SmokeTest" ] || fail 'test executable stays in the build tree'
pass 'test executable stays in the build tree'
[ ! -e "$package/bin/SmokeTest" ] || fail 'test executable is excluded from the package'
pass 'test executable is excluded from the package'

expected_root=$ROOT/build/$(uname -s)-$(uname -m)/release
assert_equal "$build_root" "$expected_root" 'build root records host and variant'
assert_equal \
    "$hello_build" \
    "$expected_root/examples/main_deliverable/app" \
    'component build state is centrally namespaced'

second_build=$("$MAKE" -C "$ROOT/examples/shared_lib")
assert_not_contains "$second_build" ' -c ' 'unchanged build does not compile'
assert_not_contains "$second_build" ' -o ' 'unchanged build does not link'
assert_not_contains "$second_build" 'cp ' 'direct package outputs need no copy'

hello_app=$ROOT/examples/main_deliverable/app
flag_build=$("$MAKE" -C "$hello_app" CXXFLAGS=-DLAZYMAKE_FLAG_TEST)
assert_contains "$flag_build" '-DLAZYMAKE_FLAG_TEST' 'changed compile flags recompile'
assert_contains "$flag_build" '/bin/hello' 'changed compile flags relink'
flag_repeat=$("$MAKE" -C "$hello_app" CXXFLAGS=-DLAZYMAKE_FLAG_TEST)
assert_not_contains "$flag_repeat" ' -c ' 'repeated compile flags do not recompile'
assert_not_contains "$flag_repeat" ' -o ' 'repeated compile flags do not relink'
"$MAKE" -C "$hello_app" -q CXXFLAGS=-DLAZYMAKE_FLAG_TEST || fail 'question mode accepts an unchanged command'
pass 'question mode accepts an unchanged command'

flag_dryrun=$("$MAKE" -C "$hello_app" -n CXXFLAGS=-DLAZYMAKE_OTHER_FLAG)
assert_contains "$flag_dryrun" '-DLAZYMAKE_OTHER_FLAG' 'dry runs show a changed command'
"$MAKE" -C "$hello_app" -q CXXFLAGS=-DLAZYMAKE_FLAG_TEST || fail 'dry runs record no command'
pass 'dry runs record no command'

link_build=$("$MAKE" -C "$hello_app" CXXFLAGS=-DLAZYMAKE_FLAG_TEST LDLIBS=-lm)
assert_not_contains "$link_build" ' -c ' 'changed link inputs do not recompile'
assert_contains "$link_build" '/bin/hello' 'changed link inputs relink'

# Records must reproduce characters that Make or the shell would interpret.
# The second note differs only after the hash, in an escaped dollar.
note="-DLAZYMAKE_NOTE='\"it'\\''s #1, \$\$A\"'"
other_note="-DLAZYMAKE_NOTE='\"it'\\''s #1, \$\$B\"'"
"$MAKE" -C "$hello_app" "CXXFLAGS=$note"
note_repeat=$("$MAKE" -C "$hello_app" "CXXFLAGS=$note")
assert_not_contains "$note_repeat" ' -c ' 'records reproduce quotes, hashes, commas, and dollars'
note_change=$("$MAKE" -C "$hello_app" "CXXFLAGS=$other_note")
assert_contains "$note_change" ' -c ' 'records keep text after a hash and beside a dollar'
# Restore the default command so only the header edit below can rebuild.
"$MAKE" -C "$hello_app"

sleep 1
cp "$HELLO_HEADER" "$HELLO_HEADER.orig"
printf '#define HELLO_GREETING "rebuilt after header edit"\n' >"$HELLO_HEADER"
"$MAKE" -C "$ROOT/examples/main_deliverable"
mv "$HELLO_HEADER.orig" "$HELLO_HEADER"
assert_equal \
    "$("$package/bin/hello")" \
    'rebuilt after header edit' \
    'header edits rebuild dependent package outputs'

mixed_dryrun=$("$MAKE" -C "$ROOT/examples/mixed_sources" -n -B)
greeter_compile=$(printf '%s\n' "$mixed_dryrun" | awk '/Greeter\.cpp/{print; exit}')
util_compile=$(printf '%s\n' "$mixed_dryrun" | awk '/util\.c/{print; exit}')
assert_contains "$greeter_compile" '-DMIXED_EXAMPLE' 'target CXXFLAGS reach C++ sources'
assert_not_contains "$greeter_compile" '-DMIXED_C_EXAMPLE' 'C++ sources exclude target CFLAGS'
assert_contains "$util_compile" '-DMIXED_C_EXAMPLE' 'target CFLAGS reach C sources'
assert_not_contains "$util_compile" '-DMIXED_EXAMPLE' 'C sources exclude target CXXFLAGS'

debug_dir=$(config_value "$ROOT/examples/main_deliverable/app" BUILDDIR BUILD_VARIANT=debug)
assert_contains "$debug_dir" '/debug/' 'BUILD_VARIANT isolates build state'
debug_package=$(config_value "$ROOT/examples/main_deliverable/app" PKGDIR BUILD_VARIANT=debug)
assert_contains "$debug_package" '/debug' 'BUILD_VARIANT isolates package state'

custom_flags=$("$MAKE" -C "$ROOT/examples/main_deliverable/app" -n -B CXXFLAGS=-O0)
assert_contains "$custom_flags" '-O3' 'LazyMake supplies default optimization'
assert_contains "$custom_flags" '-O0' 'project flags follow LazyMake defaults'

darwin_package=$(config_value \
    "$ROOT/examples/main_deliverable/app" \
    PKGDIR \
    HOST_OS=Darwin \
    HOST_ARCH=arm64)
assert_contains "$darwin_package" '/Darwin-arm64/release' 'host overrides select package identity'

FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/lazymake-v2.XXXXXX")
cp "$ROOT/Makefile.inc" "$FIXTURE/Makefile.inc"
mkdir -p \
    "$FIXTURE/app/src" \
    "$FIXTURE/assets/conf" \
    "$FIXTURE/assets/web" \
    "$FIXTURE/tests" \
    "$FIXTURE/functional" \
    "$FIXTURE/failure" \
    "$FIXTURE/outside/app" \
    "$FIXTURE/outside/shared" \
    "$FIXTURE/suites/failing" \
    "$FIXTURE/suites/passing" \
    "$FIXTURE/overlap/one" \
    "$FIXTURE/overlap/two" \
    "$FIXTURE/hooked" \
    "$FIXTURE/broken" \
    "$FIXTURE/bench" \
    "$FIXTURE/prereq" \
    "$FIXTURE/external" \
    "$FIXTURE/bin"

cat >"$FIXTURE/Build.mk" <<'EOF'
PROJECT_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
CPPFLAGS += -I$(PROJECT_ROOT) -D$(HOST_OS)
include $(PROJECT_ROOT)/Makefile.inc
EOF

# Two selected packages share a producer. A failed producer must stop both.
groups=$FIXTURE/components
mkdir -p "$groups"/shared "$groups"/left "$groups"/right "$groups"/extra \
    "$groups"/first "$groups"/second "$groups"/other
cat >"$groups/Makefile" <<'MAKE'
SUBDIRS := extra
CHECKDIRS := other $(EXTRA_SUITE)
COMPONENT_GROUPS := a b
a_SUBDIRS := shared left
b_SUBDIRS := shared right
a_CHECKDIRS := first
b_CHECKDIRS := second
left right: shared
verify: check check-a
reverse: check-b check
selected: check-a
nested: selected check
include ../Build.mk
MAKE
cat >"$groups/shared/Makefile" <<'MAKE'
package:
	@test -z "$(FAIL_BUILD)"
	@echo shared >> ../events
include ../../Build.mk
MAKE
for dir in left right extra; do
    cat >"$groups/$dir/Makefile" <<'MAKE'
package:
	@test "$(notdir $(CURDIR))" = extra || grep -qx shared ../events
	@echo $(notdir $(CURDIR)) >> ../events
include ../../Build.mk
MAKE
done
for dir in first second other; do
    cat >"$groups/$dir/Makefile" <<'MAKE'
check:
	@echo $(notdir $(CURDIR)) >> ../events
	@test "$(FAIL_SUITE)" != "$(notdir $(CURDIR))"
include ../../Build.mk
MAKE
done

events=$groups/events
"$MAKE" -C "$groups" -j4 package-a
assert_equal "$(cat "$events")" "$(printf 'shared\nleft')" 'a selected package skips checks and unrelated components'
: >"$events"
"$MAKE" -C "$groups" -j4 check-b
assert_equal "$(cat "$events")" "$(printf 'shared\nright\nsecond')" 'group suites run after their package'
: >"$events"
"$MAKE" -C "$groups" -j4 check-a check-b
assert_equal "$(sort "$events")" "$(printf 'first\nleft\nright\nsecond\nshared')" 'parallel checks build a shared component once'
: >"$events"
full_events=$(printf 'extra\nfirst\nleft\nother\nright\nsecond\nshared')
for jobs in 1 4; do
    for goals in 'check check-a' verify reverse nested; do
        : >"$events"
        "$MAKE" -C "$groups" -j"$jobs" $goals
        assert_equal "$(sort "$events")" "$full_events" "$goals runs each suite once at -j$jobs"
    done
done
: >"$events"
"$MAKE" -C "$groups" -j4 selected
assert_equal "$(cat "$events")" "$(printf 'shared\nleft\nfirst')" 'an alias can select just one group'
: >"$events"
if "$MAKE" -C "$groups" check-a FAIL_BUILD=yes >/dev/null 2>&1; then fail 'failed group package'; fi
[ ! -s "$events" ] || fail 'suites ran after a package failure'
if "$MAKE" -C "$groups" check-a FAIL_SUITE=first >/dev/null 2>&1; then fail 'failed group check'; fi
pass 'group build and suite failures propagate'
: >"$events"
if "$MAKE" -C "$groups" -j4 -k reverse FAIL_SUITE=second >"$groups/log" 2>&1; then
    fail 'a failed suite must fail the combined goal'
fi
assert_equal "$(sort "$events")" "$full_events" 'combined checks propagate failure and keep going once per suite'
: >"$events"
"$MAKE" -C "$groups" -j4 check EXTRA_SUITE=first
assert_equal "$(sort "$events")" "$full_events" 'groups can select an existing parent suite'
ln -s first "$groups/link"
for repeated in first ./first first/ left/../first link ./other 'second second' 'second ./second'; do
    if "$MAKE" -C "$groups" package "b_CHECKDIRS=$repeated" >"$groups/log" 2>&1; then
        fail "duplicate group suite: $repeated"
    fi
    assert_contains "$(cat "$groups/log")" 'listed more than once' "reject duplicate suite: $repeated"
done
if "$MAKE" -C "$groups" package BINS=check-a >"$groups/log" 2>&1; then fail 'group goal collision'; fi
assert_contains "$(cat "$groups/log")" 'component group goal collides' 'reject a group goal that shadows a binary'
"$MAKE" -C "$groups" compile-db
for dir in shared left right first second extra other; do
    [ -s "$(config_value "$groups/$dir" COMPILE_DB)" ] || fail "compile-db skipped $dir"
done
pass 'compile-db visits all packages and suites'

# OPTIONALDIRS also names app, which SUBDIRS already reaches.
cat >"$FIXTURE/Makefile" <<'EOF'
SUBDIRS := app assets
CHECKDIRS := tests functional
OPTIONALDIRS := bench prereq external app

include Build.mk
EOF

# An optional component that cannot compile proves package and check skip it.
cat >"$FIXTURE/bench/Makefile" <<'EOF'
BINS := bench

include ../Build.mk
EOF
printf '#error optional components build only on request\n' >"$FIXTURE/bench/bench.cc"

# The generated header is found through -isystem, so -MMD omits it.
cat >"$FIXTURE/prereq/Makefile" <<'EOF'
BINS := prereq
GENERATED = $(BUILD_ROOT)/generated/include/generated.h
COMPILE_PREREQUISITES = $(GENERATED)
CPPFLAGS += -isystem $(BUILD_ROOT)/generated/include

include ../Build.mk

$(GENERATED):
	@mkdir -p "$(@D)"
	@printf '#define GENERATED_VALUE 7\n' >"$@"
EOF

cat >"$FIXTURE/prereq/prereq.cc" <<'EOF'
#include <generated.h>
int main(void) { return GENERATED_VALUE == 7 ? 0 : 1; }
EOF

cat >"$FIXTURE/external/Makefile" <<'EOF'
.PHONY: compile-db
compile-db:
	@touch "$(CURDIR)/../external-described"
EOF

cat >"$FIXTURE/app/Makefile" <<'EOF'
BINS := app alpha beta nested collision
STATICLIBS := libsupport

app_SOURCES := app.cc
app_STATICLIBS = $(PKGDIR)/lib/libsupport.a
alpha_SOURCES := alpha.cc shared.cc
alpha_CXXFLAGS := -DALPHA
beta_SOURCES := beta.cc shared.cc
beta_CXXFLAGS := -DBETA
nested_SOURCES := src/nested.cc
collision_SOURCES := collision-main.cc collision.c collision.cc

TARGET_GROUPS := support
support_TARGETS := alpha
support_STATICLIBS = $(PKGDIR)/lib/libsupport.a

include ../Build.mk
EOF

cat >"$FIXTURE/app/libsupport.cc" <<'EOF'
int support_value(void)
{
    return 11;
}
EOF

cat >"$FIXTURE/app/app.cc" <<'EOF'
extern int support_value(void);

int main(void)
{
    return support_value() == 11 ? 0 : 1;
}
EOF

cat >"$FIXTURE/app/shared.cc" <<'EOF'
#if defined(ALPHA) && defined(BETA)
#error target flags leaked across shared sources
#endif
#if !defined(ALPHA) && !defined(BETA)
#error target flag is missing
#endif
int shared_value(void)
{
    return 7;
}
EOF

cat >"$FIXTURE/app/alpha.cc" <<'EOF'
extern int shared_value(void);
int main(void) { return shared_value() == 7 ? 0 : 1; }
EOF

cat >"$FIXTURE/app/beta.cc" <<'EOF'
extern int shared_value(void);
int main(void) { return shared_value() == 7 ? 0 : 1; }
EOF

cat >"$FIXTURE/app/src/nested.cc" <<'EOF'
int main(void) { return 0; }
EOF

cat >"$FIXTURE/app/collision.c" <<'EOF'
int c_value(void) { return 3; }
EOF

cat >"$FIXTURE/app/collision.cc" <<'EOF'
int cpp_value(void) { return 4; }
EOF

cat >"$FIXTURE/app/collision-main.cc" <<'EOF'
extern "C" int c_value(void);
extern int cpp_value(void);
int main(void) { return c_value() + cpp_value() == 7 ? 0 : 1; }
EOF

printf 'fixture resource\n' >"$FIXTURE/assets/conf/settings.txt"
printf 'fixture web\n' >"$FIXTURE/assets/web/index.txt"
cat >"$FIXTURE/assets/Makefile" <<'EOF'
RESOURCES := conf web

.PHONY: generated
package: generated
generated: resources
	@printf 'generated after resources\n' >"$(PKGDIR)/conf/generated.txt"

include ../Build.mk
EOF

cat >"$FIXTURE/tests/Makefile" <<'EOF'
TESTS := ConventionTest EnvironmentTest
CHECK_ENV := REQUIRED_CHECK_ENV=present

include ../Build.mk
EOF

cat >"$FIXTURE/tests/ConventionTest.cc" <<'EOF'
int main(void) { return 0; }
EOF

cat >"$FIXTURE/tests/EnvironmentTest.cc" <<'EOF'
#include <stdlib.h>
#include <string.h>
int main(void)
{
    const char *value = getenv("REQUIRED_CHECK_ENV");
    return value != 0 && strcmp(value, "present") == 0 ? 0 : 1;
}
EOF

cat >"$FIXTURE/functional/Makefile" <<'EOF'
.PHONY: check
check:
	@test -x "$(PKGDIR)/bin/app"
	@printf 'functional check ran\n' >"$(PROJECT_ROOT)/functional-ran"

include ../Build.mk
EOF

cat >"$FIXTURE/failure/Makefile" <<'EOF'
TESTS := FailTest LaterTest
CHECK_ENV = LATER_MARKER="$(PROJECT_ROOT)/later-ran"

include ../Build.mk
EOF

cat >"$FIXTURE/failure/FailTest.cc" <<'EOF'
int main(void) { return 1; }
EOF

cat >"$FIXTURE/failure/LaterTest.cc" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
int main(void)
{
    const char *path = getenv("LATER_MARKER");
    FILE *marker = path == 0 ? 0 : fopen(path, "w");
    if (marker == 0) return 1;
    fputs("later test ran\n", marker);
    fclose(marker);
    return 0;
}
EOF

cat >"$FIXTURE/outside/app/Makefile" <<'EOF'
BINS := first second
first_SOURCES := main.cc ../shared/value.cc
first_CXXFLAGS := -DVALUE=1
second_SOURCES := main.cc ../shared/value.cc
second_CXXFLAGS := -DVALUE=2

include ../../Build.mk
EOF

cat >"$FIXTURE/outside/app/main.cc" <<'EOF'
extern int shared_value(void);
int main(void) { return shared_value() == VALUE ? 0 : 1; }
EOF

cat >"$FIXTURE/outside/shared/value.cc" <<'EOF'
int shared_value(void) { return VALUE; }
EOF

cat >"$FIXTURE/suites/Makefile" <<'EOF'
TESTS := OrderTest
CHECKDIRS := failing passing
CHECK_ENV = ORDER_LOG="$(PROJECT_ROOT)/order"

include ../Build.mk
EOF

cat >"$FIXTURE/suites/OrderTest.cc" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
int main(void)
{
    FILE *log = fopen(getenv("ORDER_LOG"), "a");
    if (log == 0) return 1;
    fputs("tests\n", log);
    fclose(log);
    return 0;
}
EOF

cat >"$FIXTURE/suites/failing/Makefile" <<'EOF'
.PHONY: check
check:
	@printf 'failing\n' >>"$(PROJECT_ROOT)/order"
	@exit 1

include ../../Build.mk
EOF

cat >"$FIXTURE/suites/passing/Makefile" <<'EOF'
.PHONY: check
check:
	@printf 'passing\n' >>"$(PROJECT_ROOT)/order"

include ../../Build.mk
EOF

cat >"$FIXTURE/overlap/Makefile" <<'EOF'
CHECKDIRS := one two

include ../Build.mk
EOF

# Each suite passes only once the other has started, so they must overlap.
cat >"$FIXTURE/overlap/suite.mk" <<'EOF'
.PHONY: check
check:
	@touch "$(PROJECT_ROOT)/$(SELF)-started"
	@tries=0; while [ ! -f "$(PROJECT_ROOT)/$(PEER)-started" ]; do \
		tries=$$((tries + 1)); [ $$tries -lt 15 ] || exit 1; sleep 1; \
	done

include ../../Build.mk
EOF
printf 'SELF := one\nPEER := two\ninclude ../suite.mk\n' >"$FIXTURE/overlap/one/Makefile"
printf 'SELF := two\nPEER := one\ninclude ../suite.mk\n' >"$FIXTURE/overlap/two/Makefile"

cat >"$FIXTURE/hooked/Makefile" <<'EOF'
TESTS := HookedTest
CHECK_ENV = HOOK_MARKER="$(PROJECT_ROOT)/hook-ran"

.PHONY: hook
check: hook
hook:
	@touch "$(PROJECT_ROOT)/hook-ran"

include ../Build.mk
EOF

cat >"$FIXTURE/hooked/HookedTest.cc" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
int main(void)
{
    FILE *marker = fopen(getenv("HOOK_MARKER"), "r");
    if (marker == 0) return 1;
    fclose(marker);
    return 0;
}
EOF

cat >"$FIXTURE/broken/Makefile" <<'EOF'
BINS := broken
TESTS := NeverTest
CHECK_ENV = NEVER_MARKER="$(PROJECT_ROOT)/never-ran"

include ../Build.mk
EOF

cat >"$FIXTURE/broken/broken.cc" <<'EOF'
#error this binary never builds
EOF

cat >"$FIXTURE/broken/NeverTest.cc" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
int main(void)
{
    FILE *marker = fopen(getenv("NEVER_MARKER"), "w");
    if (marker != 0) fclose(marker);
    return 0;
}
EOF

real_uname=$(command -v uname)
cat >"$FIXTURE/bin/uname" <<EOF
#!/bin/sh
printf '%s\n' "\$1" >>"$FIXTURE/uname-calls"
exec "$real_uname" "\$@"
EOF
chmod +x "$FIXTURE/bin/uname"

(
    unset HOST_OS HOST_ARCH
    PATH="$FIXTURE/bin:$PATH" "$MAKE" -j8 -C "$FIXTURE" package
)
assert_equal "$(sort "$FIXTURE/uname-calls" | tr '\n' ' ')" '-m -s ' 'recursive Makes detect the host once'

fixture_package=$(config_value "$FIXTURE/app" PKGDIR)

[ -x "$fixture_package/bin/app" ] || fail 'package includes default and explicit binaries'
pass 'package includes default and explicit binaries'
[ -f "$fixture_package/lib/libsupport.a" ] || fail 'package includes static libraries'
pass 'package includes static libraries'
[ -f "$fixture_package/conf/settings.txt" ] || fail 'resources are packaged'
pass 'resources are packaged'
[ -f "$fixture_package/conf/generated.txt" ] || fail 'generated content waits for resources'
pass 'generated content waits for resources'

"$fixture_package/bin/app" || fail 'binary links a same-component static library'
"$fixture_package/bin/alpha" || fail 'first target owns its shared-source flags'
"$fixture_package/bin/beta" || fail 'second target owns its shared-source flags'
"$fixture_package/bin/nested" || fail 'nested sources build'
"$fixture_package/bin/collision" || fail 'same-basename C and C++ sources build'
pass 'target-owned objects cover shared, nested, and colliding sources'

fixture_dryrun=$("$MAKE" -C "$FIXTURE/app" -n -B)
alpha_link=$(printf '%s\n' "$fixture_dryrun" | awk '/\/bin\/alpha/{print; exit}')
nested_link=$(printf '%s\n' "$fixture_dryrun" | awk '/\/bin\/nested/{print; exit}')
assert_contains "$alpha_link" 'libsupport.a' 'fixture groups reach selected binaries'
assert_not_contains "$nested_link" 'libsupport.a' 'fixture groups skip unrelated binaries'

mkdir -p "$FIXTURE/groups" "$FIXTURE/bad-unknown" "$FIXTURE/bad-collision" "$FIXTURE/bad-static" \
    "$FIXTURE/bad-external-name" "$FIXTURE/bad-external-dir" "$FIXTURE/bad-external-dup" \
    "$FIXTURE/bad-external-pkgdir" "$FIXTURE/unused-external"
cat >"$FIXTURE/groups/Makefile" <<'EOF'
BINS := app extra
DYNLIBS := libplug
app_STATICLIBS = $(PKGDIR)/lib/per-target.a
TARGET_GROUPS := first hyphen-group
first_TARGETS := app
first_STATICLIBS = $(PKGDIR)/lib/first.a
hyphen-group_TARGETS := app extra libplug
hyphen-group_STATICLIBS = $(PKGDIR)/lib/second.a
include ../Build.mk
EOF

groups_pkg=$(config_value "$FIXTURE/groups" PKGDIR)
assert_equal \
    "$(expand_call "$FIXTURE/groups" '$(call target_staticlibs,app)')" \
    "$groups_pkg/lib/per-target.a $groups_pkg/lib/first.a $groups_pkg/lib/second.a" \
    'per-target archives precede matching groups in TARGET_GROUPS order'
assert_equal \
    "$(expand_call "$FIXTURE/groups" '$(call target_staticlibs,extra)')" \
    "$groups_pkg/lib/second.a" \
    'unselected groups do not contribute archives'
assert_equal \
    "$(expand_call "$FIXTURE/groups" '$(call target_staticlibs,libplug)')" \
    "$groups_pkg/lib/second.a" \
    'groups apply to shared libraries'

cat >"$FIXTURE/bad-unknown/Makefile" <<'EOF'
BINS := app
TARGET_GROUPS := core
core_TARGETS := missing
include ../Build.mk
EOF
expect_make_error "$FIXTURE/bad-unknown" \
    'TARGET_GROUPS member is not a binary, shared library, or test' \
    'unknown group members are rejected'

cat >"$FIXTURE/bad-collision/Makefile" <<'EOF'
BINS := core
TARGET_GROUPS := core
core_TARGETS := core
include ../Build.mk
EOF
expect_make_error "$FIXTURE/bad-collision" \
    'TARGET_GROUPS name collides with a target' \
    'group names that match targets are rejected'

cat >"$FIXTURE/bad-static/Makefile" <<'EOF'
BINS := app
STATICLIBS := libcore
TARGET_GROUPS := core
core_TARGETS := libcore
include ../Build.mk
EOF
expect_make_error "$FIXTURE/bad-static" \
    'TARGET_GROUPS member is not a binary, shared library, or test' \
    'static libraries are not group members'

cat >"$FIXTURE/bad-external-name/Makefile" <<'EOF'
BINS := libfoo
EXTERNAL_STATICLIBS := libfoo
libfoo_PATH = $(PKGDIR)/lib/libfoo.a
libfoo_DIR = $(PROJECT_ROOT)
include ../Build.mk
EOF
expect_make_error "$FIXTURE/bad-external-name" \
    'EXTERNAL_STATICLIBS name collides with a target or group' \
    'external static library names that match targets are rejected'

cat >"$FIXTURE/bad-external-dir/Makefile" <<'EOF'
BINS := app
app_STATICLIBS = $(PKGDIR)/lib/libfoo.a
EXTERNAL_STATICLIBS := libfoo
libfoo_PATH = $(PKGDIR)/lib/libfoo.a
include ../Build.mk
EOF
expect_make_error "$FIXTURE/bad-external-dir" \
    'EXTERNAL_STATICLIBS libfoo has an empty _DIR' \
    'linked external static libraries require a directory'

cat >"$FIXTURE/bad-external-dup/Makefile" <<'EOF'
BINS := app
app_STATICLIBS = $(PKGDIR)/lib/same.a
EXTERNAL_STATICLIBS := libfoo libbar
libfoo_PATH = $(PKGDIR)/lib/same.a
libfoo_DIR = $(PROJECT_ROOT)
libbar_PATH = $(PKGDIR)/lib/same.a
libbar_DIR = $(PROJECT_ROOT)
include ../Build.mk
EOF
expect_make_error "$FIXTURE/bad-external-dup" \
    'duplicate EXTERNAL_STATICLIBS path' \
    'linked external static library paths are unique'

cat >"$FIXTURE/bad-external-pkgdir/Makefile" <<'EOF'
BINS := app
app_STATICLIBS := $(PKGDIR)/lib/libfoo.a
EXTERNAL_STATICLIBS := libfoo
libfoo_PATH := $(PKGDIR)/lib/libfoo.a
libfoo_DIR = $(PROJECT_ROOT)
include ../Build.mk
EOF
expect_make_error "$FIXTURE/bad-external-pkgdir" \
    'expanded with an empty PKGDIR' \
    'immediate _PATH assignment with PKGDIR is rejected'

cat >"$FIXTURE/unused-external/Makefile" <<'EOF'
BINS := app
EXTERNAL_STATICLIBS := libfoo
libfoo_PATH = $(PKGDIR)/lib/libfoo.a
include ../Build.mk
EOF
config_value "$FIXTURE/unused-external" PKGDIR >/dev/null
pass 'unused external static libraries are ignored'

"$MAKE" -j8 -C "$FIXTURE/outside/app"
"$fixture_package/bin/first" || fail 'first target owns its object for an outside source'
"$fixture_package/bin/second" || fail 'second target owns its object for an outside source'
pass 'targets sharing an outside source keep their own flags'
outside_build=$(config_value "$FIXTURE/outside/app" BUILDDIR)
[ -f "$outside_build/first/__/shared/value.cc.o" ] || fail 'outside source object stays under its target'
[ ! -e "$outside_build/shared" ] || fail 'outside source object leaves its target'
pass 'outside source objects stay under their targets'

mkdir -p "$FIXTURE/archive" "$FIXTURE/inherited"
cat >"$FIXTURE/archive/Makefile" <<'EOF'
STATICLIBS := libparts
libparts_SOURCES := one.cc two.cc
include ../Build.mk
EOF
printf 'int one(void) { return 1; }\n' >"$FIXTURE/archive/one.cc"
printf 'int two(void) { return 2; }\n' >"$FIXTURE/archive/two.cc"
"$MAKE" -C "$FIXTURE/archive"
"$MAKE" -C "$FIXTURE/archive" libparts_SOURCES=one.cc
assert_not_contains "$(ar t "$fixture_package/lib/libparts.a")" 'two.cc.o' 'a dropped source leaves the archive'

cat >"$FIXTURE/inherited/Makefile" <<'EOF'
BINS := app
include ../Build.mk
$(call bin_path,app): CXXFLAGS += -DINHERITED
EOF
printf 'int main(void) { return 0; }\n' >"$FIXTURE/inherited/app.cc"
"$MAKE" -C "$FIXTURE/inherited"
inherited_repeat=$("$MAKE" -C "$FIXTURE/inherited")
assert_not_contains "$inherited_repeat" ' -c ' 'an inherited target-specific variable does not rebuild every run'

"$MAKE" -C "$FIXTURE" distclean
"$MAKE" -j8 -C "$FIXTURE" check
[ -f "$FIXTURE/functional-ran" ] || fail 'CHECKDIRS run after package completion'
pass 'CHECKDIRS run after package completion'
[ ! -e "$fixture_package/bin/bench" ] || fail 'package and check skip OPTIONALDIRS'
pass 'package and check skip OPTIONALDIRS'

if "$MAKE" -C "$FIXTURE/suites" check; then
    fail 'check fails when a CHECKDIRS suite fails'
fi
assert_equal "$(tr '\n' ' ' <"$FIXTURE/order")" 'tests failing passing ' 'serial check keeps order past a failed suite'

rm -f "$FIXTURE/order"
if "$MAKE" -j4 -C "$FIXTURE/suites" check; then
    fail 'parallel check fails when a CHECKDIRS suite fails'
fi
grep -q passing "$FIXTURE/order" || fail 'parallel check runs later suites past a failed suite'
pass 'parallel check runs later suites past a failed suite'

"$MAKE" -j2 -C "$FIXTURE/overlap" check || fail 'check overlaps suites under -j'
pass 'check overlaps suites under -j'

"$MAKE" -j8 -C "$FIXTURE/hooked" check || fail 'check prerequisites run before tests'
pass 'check prerequisites run before tests'

if "$MAKE" -j4 -C "$FIXTURE/broken" check; then
    fail 'check fails when the build fails'
fi
[ ! -e "$FIXTURE/never-ran" ] || fail 'a failed build runs no tests'
pass 'a failed build runs no tests'

if "$MAKE" -C "$FIXTURE/failure" check; then
    fail 'check fails when a declared test fails'
fi
[ -f "$FIXTURE/later-ran" ] || fail 'check continues after an earlier test fails'
pass 'check aggregates failures after running later tests'

"$MAKE" -C "$FIXTURE" BUILD_VARIANT=sanitize check
sanitize_package=$(config_value "$FIXTURE/app" PKGDIR BUILD_VARIANT=sanitize)
[ -x "$sanitize_package/bin/app" ] || fail 'BUILD_VARIANT reaches production subdirectories'
pass 'BUILD_VARIANT reaches production subdirectories'
sanitize_test_dir=$(config_value "$FIXTURE/tests" BUILDDIR BUILD_VARIANT=sanitize)
[ -x "$sanitize_test_dir/tests/ConventionTest" ] || fail 'BUILD_VARIANT reaches check directories'
pass 'BUILD_VARIANT reaches check directories'

"$MAKE" -C "$FIXTURE" clean
[ ! -d "$FIXTURE/build/$(uname -s)-$(uname -m)/release" ] || fail 'root clean removes current build variant'
pass 'root clean removes current build variant'
[ -x "$fixture_package/bin/app" ] || fail 'clean preserves the package'
pass 'clean preserves the package'

"$MAKE" -C "$FIXTURE" distclean
[ ! -d "$FIXTURE/build" ] || fail 'distclean removes all build variants'
[ ! -d "$FIXTURE/package" ] || fail 'distclean removes all package variants'
pass 'distclean removes all generated state'

# Each database line between the brackets holds one entry.
json_lines_valid()
{
    awk '
        { line[NR] = $0 }
        END {
            if (NR < 2 || line[1] != "[" || line[NR] != "]") exit 1
            for (i = 2; i < NR - 1; i++) if (line[i] !~ /^\{.*\},$/) exit 1
            if (NR > 2 && line[NR - 1] !~ /^\{.*\}$/) exit 1
        }' "$1"
}

"$MAKE" -C "$FIXTURE" compile-db
db_dir=$(config_value "$FIXTURE" BUILDDIR)
db=$db_dir/compile_commands.json
db_targets=$db_dir/compile_targets.json
app_dir=$(config_value "$FIXTURE/app" CURDIR)
[ -z "$(find "$FIXTURE/build" -name '*.o')" ] || fail 'compile-db compiles nothing'
pass 'compile-db compiles nothing'
json_lines_valid "$db" || fail 'compile-db writes a JSON array'
json_lines_valid "$db_targets" || fail 'compile-db writes a JSON target array'
pass 'compile-db writes JSON arrays'
assert_equal "$(grep -c '"file": ' "$db")" "$(grep -c '"output": ' "$db_targets")" 'every entry names its target'
assert_equal "$(grep -c "\"file\": \"$app_dir/app.cc\"" "$db")" 1 'a component reached twice appears once'
[ -f "$(config_value "$FIXTURE/app" BUILDDIR)/compile_commands.json" ] || fail 'each component keeps its own database'
pass 'each component keeps its own database'
db_target_list=$(cat "$db_targets")
assert_contains "$db_target_list" '"target": "app", "type": "BINS"' 'binaries are tagged'
assert_contains "$db_target_list" '"target": "libsupport", "type": "STATICLIBS"' 'static libraries are tagged'
assert_contains "$db_target_list" '"target": "ConventionTest", "type": "TESTS"' 'tests are tagged'
assert_contains "$db_target_list" '"target": "bench", "type": "BINS"' 'compile-db describes OPTIONALDIRS'
[ -f "$FIXTURE/external-described" ] || fail 'a Makefile without LazyMake answers compile-db'
pass 'a Makefile without LazyMake answers compile-db'
[ -f "$(config_value "$FIXTURE/prereq" BUILD_ROOT)/generated/include/generated.h" ] ||
    fail 'compile-db waits for COMPILE_PREREQUISITES'
pass 'compile-db waits for COMPILE_PREREQUISITES'

# The entry holds the compile command that the object's rule runs.
db_command=$(sed -n "s|.*\"file\": \"$app_dir/app.cc\".*\"command\": \"\(.*\)\"}.*|\1|p" "$db" |
    sed -e 's/\\"/"/g' -e 's/\\\\/\\/g')
rule_command=$("$MAKE" -C "$FIXTURE/app" -n -B | grep -- ' -c ' | grep '"app.cc"' | grep -v '^printf' | tr -s ' ')
assert_contains "$db_command" ' -c ' 'the database holds a compile command'
assert_equal "$db_command" "$rule_command" 'database commands match object rules'

"$MAKE" -C "$FIXTURE/prereq"
sleep 1
printf '#define GENERATED_VALUE 7\n' >"$(config_value "$FIXTURE/prereq" BUILD_ROOT)/generated/include/generated.h"
prereq_rebuild=$("$MAKE" -C "$FIXTURE/prereq")
assert_contains "$prereq_rebuild" ' -c ' 'a changed COMPILE_PREREQUISITES file rebuilds objects'
prereq_repeat=$("$MAKE" -C "$FIXTURE/prereq")
assert_not_contains "$prereq_repeat" ' -c ' 'unchanged COMPILE_PREREQUISITES do not rebuild'

"$MAKE" -C "$ROOT/examples/shared_lib" compile-db
shared_db=$(cat "$(config_value "$ROOT/examples/shared_lib" BUILDDIR)/compile_commands.json")
shared_targets=$(cat "$(config_value "$ROOT/examples/shared_lib" BUILDDIR)/compile_targets.json")
assert_contains "$shared_db" '-fPIC' 'shared-library entries keep their extra flags'
assert_contains "$shared_targets" '"type": "DYNLIBS"' 'shared libraries are tagged'

"$MAKE" -C "$FIXTURE" distclean

pass 'platform harness completed'
