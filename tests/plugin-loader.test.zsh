#!/usr/bin/env zsh
#
# End-to-end tests for zredis.plugin.zsh rebuild detection and loading.
# Each case runs in a fresh `zsh -f` against a scratch copy of the repository,
# performing real builds and real module loads.
#
# Usage: zsh tests/plugin-loader.test.zsh
#

emulate -L zsh;
setopt err_return no_unset pipe_fail extended_glob;

readonly REPO_DIR="${${(%):-%N}:A:h:h}";
readonly WORK_DIR="$(mktemp -d "${${TMPDIR:-/tmp}%/}/zredis-loader-test.XXXXXX")";
readonly COPY_DIR="${WORK_DIR}/zredis";
readonly SRC_DIR="${COPY_DIR}/module/Src/zshell";
readonly MANIFEST="${COPY_DIR}/module/BUILD_MANIFEST";

integer passed=0 failed=0;
typeset out="";

trap 'command rm -rf "${WORK_DIR}"' EXIT;

function setup_copy() {
  command mkdir -p "${COPY_DIR}";
  command cp -R "${REPO_DIR}/module" "${REPO_DIR}/zredis.plugin.zsh" "${REPO_DIR}/zredis_compile" "${COPY_DIR}/";
  [[ -f "${REPO_DIR}/zredis_needs_rebuild" ]] && command cp "${REPO_DIR}/zredis_needs_rebuild" "${COPY_DIR}/";
  return 0;
}

# Sources the plugin in a pristine shell; prints its output plus a status line.
function run_plugin() {
  local extra="${1:-}" script="${WORK_DIR}/run.zsh";
  print -r -- "${extra}" >! "${script}";
  command cat >> "${script}" <<EOF
source '${COPY_DIR}/zredis.plugin.zsh';
integer rc=\$?;
print "RC=\${rc}";
zmodload -e zshell/zredis && print LOADED || print NOT_LOADED;
print "MODULE_PATH_COUNT=\${#\${(@M)module_path:#${COPY_DIR}/module/Src}}";
EOF
  out="$(command env -u ZREDIS_REPO_DIR zsh -f "${script}" 2>&1)" || true;
  return 0;
}

function check() {
  local description="${1}" pattern="${2}";
  [[ "${out}" == ${~pattern} ]] && {
    (( ++passed )); print -r -- "ok     - ${description}";
  } || {
    (( ++failed )); print -r -- "not ok - ${description}"; print -r -- "${out}" | command sed 's/^/         | /';
  }
  return 0;
}

function make_bundle_link_missing_lib() {
  local bundle="${SRC_DIR}/db.bundle" dep;
  dep="$(command otool -L "${bundle}" | command awk '/hiredis/ { print $1; exit }')";
  command install_name_tool -change "${dep}" "${dep:h}/libhiredis.0.0.0-missing.dylib" "${bundle}" 2>/dev/null;
  command codesign -fs - "${bundle}" 2>/dev/null;
  return 0;
}

setup_copy;

print "# first load without a build manifest";
command rm -f "${MANIFEST}";
run_plugin;
check "rebuilds when the build manifest is missing" "*is building*";
check "module loads after rebuild" "*[[:space:]]LOADED*";
check "plugin returns success" "*RC=0*";
[[ -f "${MANIFEST}" ]] && out="manifest present" || out="manifest absent";
check "build writes a manifest" "manifest present";

print "# steady state";
run_plugin;
check "does not rebuild when nothing changed" "^(*is building*)";
check "module loads" "*[[:space:]]LOADED*";

print "# module_path deduplication";
run_plugin "source '${COPY_DIR}/zredis.plugin.zsh';";
check "plugin directory appears once in module_path after sourcing twice" "*MODULE_PATH_COUNT=1*";

print "# already loaded module";
run_plugin "source '${COPY_DIR}/zredis.plugin.zsh'; command rm -f '${MANIFEST}';";
check "does not rebuild while the module is loaded in the shell" "^(*is building*)";
check "returns success while the module is loaded" "*RC=0*";
run_plugin;

print "# linked library removed by a package upgrade";
command sed -i '' 's|^dep \(.*\)/\([^/]*\)$|dep \1/missing-\2|' "${MANIFEST}";
run_plugin;
check "rebuilds when a linked library no longer exists" "*no longer exists*is building*";
check "module loads after rebuild" "*[[:space:]]LOADED*";

print "# zsh upgraded";
command sed -i '' 's|^zsh .*|zsh 0.0.0|' "${MANIFEST}";
run_plugin;
check "rebuilds when built for a different zsh version" "*zsh 0.0.0*is building*";

print "# sources changed";
command touch -t "$(command date -v+1M '+%Y%m%d%H%M.%S')" "${SRC_DIR}/db.c";
run_plugin;
check "rebuilds when sources are newer than the build" "*db.c*is building*";
command touch "${SRC_DIR}/db.c";
run_plugin;

print "# bundle fails to load despite a valid manifest";
make_bundle_link_missing_lib;
run_plugin;
check "rebuilds after a failed load" "*failed to load*is building*";
check "module loads after recovery" "*[[:space:]]LOADED*";
check "returns success after recovery" "*RC=0*";

print "# build failure with a bundle that cannot load";
make_bundle_link_missing_lib;
run_plugin "export CC=/usr/bin/false;";
check "returns failure when the build fails" "*RC=1*";
check "module is not loaded when the build fails" "*NOT_LOADED*";

print "";
print "passed: ${passed}, failed: ${failed}";
(( failed == 0 ));
